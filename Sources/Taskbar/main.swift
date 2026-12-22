import CoreImage
import SQLite3
import AppKit
import CoreText

let arguments = CommandLine.arguments
let dock = DockControl()
let desktop = DesktopIcons()
let arranger = DesktopArranger()
let recycleBin = RecycleBin()
let cursors = WindowsCursors()
let wallpaper = Wallpaper()
let lockScreen = LockScreen()

func otherInstanceRunning() -> Bool {
    NSRunningApplication.runningApplications(withBundleIdentifier: "local.win10taskbar")
        .contains { $0.processIdentifier != getpid() && !$0.isTerminated }
}

if arguments.contains("--restore-dock") {
    dock.restore()
    desktop.restore()
    arranger.restore()
    recycleBin.remove()
    cursors.restore()
    lockScreen.restore()
    wallpaper.restore()
    exit(0)
}
if arguments.contains("--watchdog-restore") {
    // A relaunched taskbar owns the backup now; leave it alone.
    if !otherInstanceRunning() { dock.restore(); desktop.restore(); arranger.restore(); recycleBin.remove(); cursors.restore(); lockScreen.restore(); wallpaper.restore() }
    exit(0)
}
if let i = arguments.firstIndex(of: "--snapshot"), i + 1 < arguments.count {
    _ = NSApplication.shared
    snapshot(into: URL(fileURLWithPath: arguments[i + 1]))
    exit(0)
}
if arguments.contains("--selftest") {
    selfTest()
    exit(0)
}
if otherInstanceRunning() { exit(0) }

final class AppDelegate: NSObject, NSApplicationDelegate {
    var bar: Bar?
    var hud: HUD?
    var titleBars: TitleBars?
    var signalSources: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        Updater.start()
        for url in Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? [] {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signalSources.append(source)
        }
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }

        do {
            startWatchdog()
            try dock.hide()
        } catch {
            windowsAlert(title: "Could not back up the Dock settings", message: "The Dock was not changed. \(error.localizedDescription)")
        }
        bar = Bar()
        PeopleTBOverlay.shared.start()
        hud = HUD(tray: bar!.tray)
        _ = AltTab(model: bar!.model)   // keeps itself in AltTab.shared
        _ = TaskView(model: bar!.model)  // likewise TaskView.shared
        if isWindows11 { Weather.shared.start() }
        _ = NowPlaying.shared   // listening from the start, so quick settings knows what is playing
        if isWindows11 { LocationAccess.shared.request() }   // for Wi-Fi names; asks only once
        titleBars = TitleBars()   // Windows title bars, on a couple of apps for now
        desktop.start()
        cursors.apply()
        lockScreen.restore()
        if isWindows11 { wallpaper.apply() } else { wallpaper.restore() }
        lockScreen.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { recycleBin.install(); arranger.start() }   // after the Dock has restarted
    }

    /// Restores the Dock if we are force quit or crash.
    func startWatchdog() {
        let watchdog = Process()
        watchdog.executableURL = URL(fileURLWithPath: "/bin/sh")
        watchdog.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 1; done; exec \"$2\" --watchdog-restore",
                              "sh", String(getpid()), Bundle.main.executablePath!]
        try? watchdog.run()
    }

    func applicationWillTerminate(_ notification: Notification) {
        dock.restore()
        desktop.restore()
        arranger.restore()
        recycleBin.remove()
        cursors.restore()
        lockScreen.restore()
        wallpaper.restore()
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()

func selfTest() {
    func check(_ ok: Bool, _ name: String) {
        guard ok else { print("FAIL: \(name)"); exit(1) }
        print("ok: \(name)")
    }

    let discordIDs = ["/Applications/Discord.app": "d"]
check(appPath("/Users/a/app-2/Discord.app", id: "d", pins: [], idAt: { discordIDs[$0] }) == "/Applications/Discord.app", "self-updated app uses one button")
check(appPath("/tmp/Other.app", id: "o", pins: [], idAt: { discordIDs[$0] }) == "/tmp/Other.app", "other apps keep their path")
let test = DockControl(domain: "local.win10taskbar.selftest",
                           backupURL: FileManager.default.temporaryDirectory.appendingPathComponent("win10-selftest.json"))
    try? FileManager.default.removeItem(at: test.backupURL)
    let original = DockBackup(orientation: "right", autohide: false, autohideDelay: nil)
    test.apply(original)
    do {
        try test.hide()
        check(test.current() == DockBackup(orientation: "bottom", autohide: true, autohideDelay: 1000, menuBarHidden: true, minimizeEffect: "scale"), "dock and menu bar hidden")
        try test.hide()   // as after a crash: must keep the first backup
        test.restore()
    } catch { check(false, "dock backup: \(error)") }
    check(test.current() == original, "dock restored, unset key removed again")
    check(!FileManager.default.fileExists(atPath: test.backupURL.path), "backup deleted")
    test.apply(DockBackup())

    let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
    check(clamped(CGRect(x: 0, y: 25, width: 500, height: 775), screen: screen) == CGRect(x: 0, y: 25, width: 500, height: 735), "tall window shrunk")
    check(clamped(CGRect(x: 0, y: 25, width: 500, height: 300), screen: screen) == nil, "clear window untouched")
    check(clamped(CGRect(x: 0, y: 740, width: 500, height: 50), screen: screen) == CGRect(x: 0, y: 710, width: 500, height: 50), "low window moved up")
    check(clamped(CGRect(x: 1200, y: 25, width: 500, height: 900), screen: screen) == nil, "other display untouched")

    let halves = CGContext(data: nil, width: 2, height: 1, bitsPerComponent: 8, bytesPerRow: 8, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    halves.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    halves.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
    halves.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
    halves.fill(CGRect(x: 1, y: 0, width: 1, height: 1))
    let mean = averageColor(halves.makeImage()!, in: CGRect(x: 0, y: 0, width: 2, height: 1))?.redComponent ?? 0
    check(mean > 0.3 && mean < 0.7, "average of black and white is grey")
    let standIn = NSColor(srgbRed: 78 / 255, green: 78 / 255, blue: 87 / 255, alpha: 1)
    check(seenColor(standIn) != standIn && seenColor(.black.usingColorSpace(.sRGB)!).redComponent == 0, "only the sidebar stand-in is swapped")
    check(wheelTarget(from: 0, lines: -3, end: 500) == 99 && wheelTarget(from: 40, lines: 3, end: 500) == 0
          && wheelTarget(from: 480, lines: -3, end: 500) == 500, "wheel notch distance and ends")
    // Command down, a key 50ms later, up at 100ms, handled 80ms late: the key is 130ms old by then.
    check(sinceInputAtEvent(0.13, lag: 0.08) < 0.1 && sinceInputAtEvent(2, lag: -1) == 2, "late handling does not turn a shortcut into a tap")
    check(letterGroups(["1Password", "Access", "acrobat", "Éclair", "Excel"]).map { "\($0.letter)\($0.range.count)" } == ["#1", "A2", "E2"], "start menu letter groups")
    check(bounceDirection(before: [1: false], after: [1: true]) == 1, "minimize bounces down")
    check(bounceDirection(before: [1: true], after: [1: false]) == -1, "restore bounces up")
    check(bounceDirection(before: [:], after: [1: false]) == nil, "opening an app stays still")
    check(bounceDirection(before: [:], after: [1: true]) == nil
          && bounceDirection(before: [1: true, 2: false], after: [2: false]) == nil
          && bounceDirection(before: [1: false], after: [1: false, 2: false]) == nil,
          "windows coming and going stay still")
    check(!showsActive(focused: true, anyMinimized: true) && !showsActive(focused: nil, anyMinimized: true)
          && showsActive(focused: false, anyMinimized: true) && showsActive(focused: nil, anyMinimized: false), "nothing lit after minimizing")

    check((0..<4).map { shift($0, from: 0, to: 2) } == [0, -1, -1, 0], "drag right makes room")
    check((0..<4).map { shift($0, from: 3, to: 1) } == [0, 1, 1, 0], "drag left makes room")

    check(moved(["a", "b", "c"], "a", to: 2) == ["b", "c", "a"], "drag right")
    check(moved(["a", "b", "c"], "c", to: -3) == ["c", "a", "b"], "drag past left end")
    check(moved(["a", "b"], "x", to: 0) == ["a", "b"], "unknown item ignored")

    check(placed(["a"], "b", at: 0) == ["b", "a"], "tray icon dragged out")
    check(placed(["a", "b"], "a", at: 9) == ["b", "a"], "tray icon reordered")
    check(placed(["a", "b"], "a", at: nil) == ["b"], "tray icon hidden again")

    check([0, 73, 100].map { batteryGlyph(percent: $0, pluggedIn: false) } == [0xE850, 0xE857, 0xE83F], "battery icons")
    check([0, 73, 90, 100].map { batteryGlyph(percent: $0, pluggedIn: true) } == [0xE85A, 0xE861, 0xE83E, 0xEA93], "charging icons")

    // A 600pt-tall display to the right of an 800pt primary, bottom edges level.
    let second = axRect(CGRect(x: 1000, y: 0, width: 800, height: 600), primaryHeight: 800)
    check(second == CGRect(x: 1000, y: 200, width: 800, height: 600), "second display coordinates")
    check(clamped(CGRect(x: 1100, y: 300, width: 400, height: 500), screen: second) == CGRect(x: 1100, y: 300, width: 400, height: 460), "window shrunk on second display")

    // Chevron's left edge at 500, two icons already there: slots start at 428, 452, 476.
    check([100, 430, 460, 490, 600].map { traySlot(x: $0, chevronLeft: 500, others: 2) } == [0, 0, 1, 2, 2], "tray drop slot")

    // Real files in a throwaway folder: icons go on, come off, and existing ones survive.
    let files = FileManager.default
    let temp = files.temporaryDirectory.appendingPathComponent("win10-desktop-\(getpid())")
    let inside = temp.appendingPathComponent("Desktop")
    try? files.createDirectory(at: inside.appendingPathComponent("folder"), withIntermediateDirectories: true)
    for name in ["note.txt", "a.zip", "photo.png", "thing.xyz", "mine.txt"] {
        try? Data("x".utf8).write(to: inside.appendingPathComponent(name))
    }
    try? files.createDirectory(at: inside.appendingPathComponent("project/.git"), withIntermediateDirectories: true)
    let other = temp.appendingPathComponent("Downloads/more.zip")
    try? files.createDirectory(at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? Data("x".utf8).write(to: other)
    let sample = NSImage(named: NSImage.folderName)!
    let url = { (name: String) in inside.appendingPathComponent(name) }
    check(["folder", "note.txt", "a.zip", "photo.png", "thing.xyz"].map { DesktopIcons.kind(of: url($0)) } == ["folder", "text", "zip", nil, "generic"], "desktop kinds")
    check(NSWorkspace.shared.setIcon(sample, forFile: url("mine.txt").path), "user's own icon set up")
    let icons = DesktopIcons(folders: [inside, temp.appendingPathComponent("Downloads")], recordURL: temp.appendingPathComponent("record.json"), icon: { _ in sample })
    let old = Date(timeIntervalSince1970: 1_000_000_000)
    for name in ["folder", "a.zip", "thing.xyz"] { try? files.setAttributes([.modificationDate: old], ofItemAtPath: url(name).path) }
    let dated = { ["folder", "a.zip", "thing.xyz"].allSatisfy { (try? files.attributesOfItem(atPath: url($0).path))?[.modificationDate] as? Date == old } }
    icons.apply()
    icons.apply()
    check(dated(), "adding icons leaves date modified alone")
    check(["folder", "note.txt", "a.zip", "thing.xyz"].allSatisfy { DesktopIcons.hasCustomIcon(url($0)) }, "desktop icons applied")
    check(!DesktopIcons.hasCustomIcon(url("photo.png")), "pictures keep their thumbnail")
    check(DesktopIcons.hasCustomIcon(other) && !DesktopIcons.hasCustomIcon(url("project")), "second folder done, git project skipped")
    try? files.moveItem(at: url("note.txt"), to: url("renamed.txt"))
    icons.restore()
    check(dated(), "removing icons leaves date modified alone")
    check(["folder", "renamed.txt", "a.zip", "thing.xyz"].allSatisfy { !DesktopIcons.hasCustomIcon(url($0)) }, "desktop icons removed, also after rename")
    check(!DesktopIcons.hasCustomIcon(other), "second folder restored")
    check(DesktopIcons.hasCustomIcon(url("mine.txt")), "user's own icon untouched")
    check((try? String(contentsOf: url("renamed.txt"), encoding: .utf8)) == "x", "file contents untouched")
    try? files.removeItem(at: temp)

    let win = { (x: CGFloat) -> [[String: Any]] in [[kCGWindowNumber as String: 7, kCGWindowBounds as String: ["X": x, "Y": CGFloat(0), "Width": CGFloat(10), "Height": CGFloat(10)]]] }
    check(windowsSignature(win(1), front: 1) == windowsSignature(win(1), front: 1) && windowsSignature(win(1), front: 1) != windowsSignature(win(2), front: 1)
          && windowsSignature(win(1), front: 1) != windowsSignature(win(1), front: 2), "window changes are noticed")
    check([nil, "", "0", "3", "12", "•"].map(badgeText) == [nil, nil, nil, "3", "9+", ""], "badge text")
    check(unreadTotal([]) == nil && unreadTotal(["", "3"]) == "4" && unreadTotal(["9+", "1"]) == "9+", "unread total")
    check(mediaKey(data1: 0x00000A00)?.key == .volumeUp && mediaKey(data1: 0x00070B00)?.down == false && mediaKey(data1: 0x00100A00) == nil, "media key decoding")
    let noticePath = NSTemporaryDirectory() + "notices-\(getpid()).db"
    let payload = try! PropertyListSerialization.data(fromPropertyList: ["req": ["titl": "Hi", "body": "There"]], format: .binary, options: 0)
    var noticeDB: OpaquePointer?
    sqlite3_open(noticePath, &noticeDB)
    sqlite3_exec(noticeDB, "CREATE TABLE app(app_id, identifier); CREATE TABLE record(app_id, uuid, delivered_date, data); INSERT INTO app VALUES(1,'a.b'); INSERT INTO record VALUES(1, x'AB', 5, x'\(payload.map { String(format: "%02x", $0) }.joined())')", nil, nil, nil)
    sqlite3_close(noticeDB)
    check(readNotifications(path: noticePath) == [Notice(id: "AB", bundleID: "a.b", title: "Hi", body: "There", date: Date(timeIntervalSinceReferenceDate: 5))], "notification reading")
    check(readNotifications(path: noticePath + ".missing") == nil, "unreadable notifications")
    let note = { (id: String, app: String, age: Double) in Notice(id: id, bundleID: app, title: id, body: "", date: Date(timeIntervalSinceReferenceDate: 1000 - age)) }
    let list = [note("1", "x", 1), note("2", "y", 5), note("3", "x", 500)]
    let now = Date(timeIntervalSinceReferenceDate: 1000)
    check(arrivals(list, seen: nil, now: now).isEmpty && arrivals(list, seen: ["2"], now: now).map(\.id) == ["1"], "new notification detection")
    check(grouped(list).map { $0.map(\.id) } == [["1", "3"], ["2"]], "notification grouping")
    let net = { WiFiNetwork(name: $0, strength: $1, secured: true) }
    check(listed([net("a", -80), net("b", -40), net("a", -60), net("c", -90)], current: "c").map { "\($0.name)\($0.strength)" } == ["c-90", "b-40", "a-60"], "Wi-Fi list order")
    check(sender("com.apple.scripteditor2", title: "Claude Code") == "com.anthropic.claudefordesktop" && sender("com.apple.ScriptEditor2", title: "Other") == "com.apple.ScriptEditor2", "Claude Code notifications show as Claude")
    check(["1", "4", "9+"].allSatisfy { let box = centredOutline($0, font: .systemFont(ofSize: 11), center: CGPoint(x: 8, y: 8)).boundingBoxOfPath
        return abs(box.midX - 8) < 0.01 && abs(box.midY - 8) < 0.01 }, "badge number centred")
    try? FileManager.default.removeItem(atPath: noticePath)
    check(stepped(0.5, up: true, fine: false) == 0.5625 && stepped(0, up: false, fine: false) == 0 && stepped(1, up: true, fine: true) == 1, "volume and brightness steps")

    func tap(_ steps: [(NSEvent.ModifierFlags, TimeInterval)], lastInput: TimeInterval = -100) -> Bool {
        var recogniser = CommandTap()
        return steps.map { recogniser.flagsChanged($0.0, now: $0.1, sinceInput: $0.1 - lastInput) }.contains(true)
    }
    check(tap([(.command, 1), ([], 1.1)]), "command tap opens Start")
    check(!tap([(.command, 1), ([], 1.2)], lastInput: 1.1), "cmd+C does not")
    check(!tap([(.command, 1), ([], 2)]), "holding command does not")
    check(!tap([(.command, 1), ([.command, .shift], 1.1), (.command, 1.2), ([], 1.3)]), "cmd+shift does not")
    check(tap([(.command, 1), ([], 1.1)], lastInput: 0.9), "typing just before still opens")

    check([0, 1, 2].map { windowsSlot($0, height: 920) } == [CGPoint(x: 62, y: 44), CGPoint(x: 62, y: 152), CGPoint(x: 62, y: 44 + 108 * 2)], "windows icon grid")

    check(windowsSlot(8, height: 920) == CGPoint(x: 170, y: 44), "second column")

    let binTemp = files.temporaryDirectory.appendingPathComponent("win10-bin-\(getpid())")
    let fake = { (path: String, identifier: String) -> URL in
        let app = binTemp.appendingPathComponent(path)
        try? files.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        NSDictionary(object: identifier, forKey: "CFBundleIdentifier" as NSString)
            .write(to: app.appendingPathComponent("Contents/Info.plist"), atomically: true)
        return app
    }
    let ourBin = RecycleBin(url: binTemp.appendingPathComponent("Recycle Bin.app"), template: fake("template.app", RecycleBin.identifier))
    ourBin.install()
    check(ourBin.isOurs, "recycle bin added")
    ourBin.remove()
    check(!files.fileExists(atPath: ourBin.url.path), "recycle bin removed")
    let theirs = RecycleBin(url: fake("theirs.app", "com.example.other"), template: ourBin.template)
    theirs.install()
    theirs.remove()
    check(files.fileExists(atPath: theirs.url.path) && !theirs.isOurs, "someone else's app of that name untouched")
    try? files.removeItem(at: binTemp)

    let big = CGSize(width: 800, height: 600)
    let ghost = ScreenWindow(pid: 9, layer: 101, alpha: 0, size: big)
    let word = ScreenWindow(pid: 2, layer: 0, alpha: 1, size: big)
    check(focusTarget(front: 9, windows: [ghost, word], regular: [2]) == 2, "focus taken back from invisible panel")
    check(focusTarget(front: 9, windows: [ScreenWindow(pid: 9, layer: 101, alpha: 1, size: big), word], regular: [2]) == nil, "open menu keeps focus")
    check(focusTarget(front: 2, windows: [ghost, word], regular: [2]) == nil, "normal app keeps focus")

    check(maximizedFrame(screen: screen, topInset: 38) == CGRect(x: 0, y: 38, width: 1000, height: 722), "maximize stops above the bar")
    check(maximizedFrame(screen: screen, topInset: 38, bar: 0) == CGRect(x: 0, y: 38, width: 1000, height: 762)
          && clamped(CGRect(x: 0, y: 740, width: 500, height: 50), screen: screen, bar: 0) == nil, "auto-hidden bar gives windows the space back")

    let dot = CGContext(data: nil, width: 5, height: 5, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    dot.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
    dot.fill(CGRect(x: 2, y: 2, width: 1, height: 1))
    let halo = NSBitmapImageRep(cgImage: outlined(dot.makeImage()!))
    check(halo.colorAt(x: 1, y: 2)!.redComponent > 0.9 && halo.colorAt(x: 1, y: 2)!.alphaComponent > 0.9
          && halo.colorAt(x: 2, y: 2)!.redComponent < 0.1 && halo.colorAt(x: 0, y: 0)!.alphaComponent < 0.1, "cursor outline")

    check(cornerRects(CGRect(x: 100, y: 50, width: 400, height: 300)).map(\.origin)
          == [CGPoint(x: 100, y: 50), CGPoint(x: 100, y: 340), CGPoint(x: 490, y: 340), CGPoint(x: 490, y: 50)], "square corner positions")

    check(["a.txt", "New folder"].allSatisfy(Files.validName) && ["", "  ", "a/b", "a:b", ".."].allSatisfy { !Files.validName($0) }, "file names checked")
    check(Files.newFolderName(existing: ["New folder", "new folder (2)"]) == "New folder (3)", "new folder name")
    let explore = files.temporaryDirectory.appendingPathComponent("win10-explore-\(getpid())")
    try? files.createDirectory(at: explore.appendingPathComponent("zeta"), withIntermediateDirectories: true)
    try? Data("one".utf8).write(to: explore.appendingPathComponent("a.txt"))
    try? Data("two".utf8).write(to: explore.appendingPathComponent("b.txt"))
    let listed = (try? Files.list(explore, hidden: false)) ?? []
    check(Files.sorted(listed, by: .name, ascending: true).map(\.name) == ["zeta", "a.txt", "b.txt"], "folders listed first")
    check(Files.sorted(listed, by: .name, ascending: false).map(\.name) == ["zeta", "b.txt", "a.txt"], "reverse sort keeps folders first")
    check((try? Files.rename(explore.appendingPathComponent("a.txt"), to: "b.txt")) == nil
          && (try? String(contentsOf: explore.appendingPathComponent("b.txt"), encoding: .utf8)) == "two", "rename never overwrites")
    check((try? Files.rename(explore.appendingPathComponent("a.txt"), to: "c.txt")) != nil
          && (try? String(contentsOf: explore.appendingPathComponent("c.txt"), encoding: .utf8)) == "one", "rename works")
    let browser = ExplorerModel()
    browser.go(explore)
    browser.go(explore.appendingPathComponent("zeta"))
    browser.goBack()
    check(browser.folder == explore && browser.forward.count == 1, "back and forward")
    let copied = (try? Files.transfer([explore.appendingPathComponent("b.txt")], into: explore, move: false))?.first
    check(copied?.lastPathComponent == "b - Copy.txt" && (try? String(contentsOf: explore.appendingPathComponent("b.txt"), encoding: .utf8)) == "two", "paste never overwrites")
    check((try? Files.transfer([explore], into: explore.appendingPathComponent("zeta"), move: true)) == nil, "folder can't go inside itself")
    check(Files.sizeLabel(1_234_567) == "1,206 KB" && Files.sizeLabel(0) == "0 KB", "size label")
    check((try? Files.zip([explore.appendingPathComponent("b.txt")], in: explore))?.lastPathComponent == "b.zip", "zip")
    let zipped = try? Files.zip([explore.appendingPathComponent("b.txt")], in: explore)
    let unpacked = explore.appendingPathComponent("unpacked")
    check(zipped != nil && (try? Files.extract(zipped!, to: unpacked)) != nil
          && (try? String(contentsOf: unpacked.appendingPathComponent("b.txt"), encoding: .utf8)) == "two", "extract")
    try? Data("keep".utf8).write(to: unpacked.appendingPathComponent("b.txt"))
    check(zipped != nil && (try? Files.extract(zipped!, to: unpacked)) != nil
          && (try? String(contentsOf: unpacked.appendingPathComponent("b.txt"), encoding: .utf8)) == "keep", "extract never overwrites")
    check(Files.archiveBase(URL(fileURLWithPath: "/x/src.tar.gz")) == "src" && Files.archiveBase(URL(fileURLWithPath: "/x/a.b.zip")) == "a.b", "archive name")
    try? files.removeItem(at: explore)

    let monitorArea = CGRect(x: 0, y: 0, width: 1000, height: 800), menuSize = CGSize(width: 200, height: 100)
    check(menuOrigin(at: CGPoint(x: 950, y: 20), size: menuSize, screen: monitorArea) == CGPoint(x: 800, y: 20), "menu flips up and stays on screen")
    check(menuOrigin(at: CGPoint(x: 50, y: 500), size: menuSize, screen: monitorArea) == CGPoint(x: 50, y: 400), "menu opens below the pointer")
    check(menuStep([true, false, true], from: 0, by: 1) == 2 && menuStep([true, false, true], from: 0, by: -1) == 2
          && menuStep([false, true], from: nil, by: 1) == 1, "menu arrow keys skip separators")
    do {
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_765_454_400)   // Thursday 11 Dec 2025, 12:00 UTC
        func file(_ name: String, size: Int? = 100, daysAgo: Double = 0) -> FileEntry {
            FileEntry(url: URL(fileURLWithPath: "/tmp/" + name), name: name, modified: now.addingTimeInterval(-daysAgo * 86400), type: "Text", size: size, isFolder: false)
        }
        check(groupLabel(file("apple"), by: .name) == "A - H" && groupLabel(file("Zed"), by: .name) == "Q - Z"
              && groupLabel(file("7up"), by: .name) == "0 - 9" && groupLabel(file("_x"), by: .name) == "Other", "group by name ranges")
        check(groupLabel(file("a", size: 0), by: .size) == "Empty" && groupLabel(file("a", size: 20_000), by: .size) == "Small"
              && groupLabel(file("a", size: 5_000_000_000), by: .size) == "Gigantic", "group by size buckets")
        check(groupLabel(file("a"), by: .modified, now: now, calendar: utc) == "Today"
              && groupLabel(file("a", daysAgo: 1), by: .modified, now: now, calendar: utc) == "Yesterday"
              && groupLabel(file("a", daysAgo: 400), by: .modified, now: now, calendar: utc) == "A long time ago", "group by date")
        let grouped = groupRows([file("b"), file("zz"), file("c")], by: .name)
        check(grouped.map(\.label) == ["A - H", "Q - Z"] && grouped[0].rows.count == 2 && groupRows([file("b")], by: nil).count == 1, "rows grouped in first-seen order")
    }
    check(snapFrame(snapLayouts[0][1], in: CGRect(x: 0, y: 38, width: 1000, height: 762)) == CGRect(x: 500, y: 38, width: 500, height: 762)
          && snapFrame(snapLayouts[4][3], in: CGRect(x: 0, y: 0, width: 1000, height: 800)) == CGRect(x: 500, y: 400, width: 500, height: 400),
          "snap zones fill the screen area")
    let tileSize = CGSize(width: 84, height: 52)
    check(settingsMatches("hide task").map(\.page) == ["taskbar"] && settingsMatches("accent").first?.page == "colors"
          && settingsMatches("zzz").isEmpty && settingsMatches("update").map(\.title) == ["Check for updates"],
          "find a setting matches every word and goes to its page")
    check(wheelVolume(0.5, delta: 3) == 0.52 && wheelVolume(0.01, delta: -1) == 0 && wheelVolume(1, delta: 1) == 1 && wheelVolume(0.3, delta: 0) == 0.3,
          "the wheel over the speaker moves volume 2% a notch")
    let snapScreen = CGRect(x: 0, y: 0, width: 1000, height: 800)
    check(dragSnapZone(CGPoint(x: 500, y: 799), screen: snapScreen) == CGRect(x: 0, y: 0, width: 1, height: 1)
          && dragSnapZone(CGPoint(x: 0, y: 400), screen: snapScreen) == CGRect(x: 0, y: 0, width: 0.5, height: 1)
          && dragSnapZone(CGPoint(x: 999, y: 10), screen: snapScreen) == CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
          && dragSnapZone(CGPoint(x: 500, y: 400), screen: snapScreen) == nil,
          "dragging a title bar to an edge snaps as Windows does")
    check(tabDrop(index: 0, offset: 50, widths: [100, 100, 100]) == (0, 0) && tabDrop(index: 0, offset: 60, widths: [100, 100, 100]) == (1, 100)
          && tabDrop(index: 0, offset: 260, widths: [100, 100, 100]) == (2, 200) && tabDrop(index: 2, offset: -120, widths: [100, 100, 100]) == (1, -100),
          "explorer tabs trade places past a neighbour's middle")
    check(systemMenuEntries(maximized: true, minimize: {}, maximize: {}, close: {}).map(\.title) == ["Restore", "Minimize", "", "Close"]
          && systemMenuEntries(maximized: false, minimize: {}, maximize: {}, close: {}).map(\.title) == ["Minimize", "Maximize", "", "Close"],
          "title-bar menu offers Restore or Maximize, as Windows does")
    check(slideFade(elapsed: 0, duration: 0.25, entering: true) == 0 && slideFade(elapsed: 0.1, duration: 0.25, entering: true) == 1
          && slideFade(elapsed: 0.05, duration: 0.167, entering: false) == 1 && slideFade(elapsed: 0.167, duration: 0.167, entering: false) == 0,
          "flyouts fade in over the first 83ms and out over the last")
    check(snapZone(at: CGPoint(x: 20, y: 26), in: snapLayouts[0], size: tileSize) == 0
          && snapZone(at: CGPoint(x: 60, y: 26), in: snapLayouts[0], size: tileSize) == 1
          && snapZone(at: CGPoint(x: 60, y: 40), in: snapLayouts[3], size: tileSize) == 2
          && snapZone(at: CGPoint(x: 42, y: 26), in: snapLayouts[0], size: tileSize) == nil, "snap hover finds only the zone under the pointer")
    let reference = CardMetrics.altTab(visibleHeight: 1500), laptopCards = CardMetrics.altTab(visibleHeight: 875)
    check(altTabRows([400, 300, 400], maxWidth: 1200, gap: 32) == [[0, 1, 2]] && altTabRows([400, 300, 400], maxWidth: 1000, gap: 32) == [[0, 1], [2]]
          && reference.width(CGSize(width: 1600, height: 900)) == 395 && reference.width(nil) == 355, "alt-tab cards: shape and rows")
    check(reference == CardMetrics(height: 270, reference: (270, 48, 32, 70)) && reference.header == 48 && reference.font == 15
          && reference.icon == 20 && reference.gap == 32 && reference.pad == 70 && reference.ring == 4, "alt-tab at the screenshot's size matches it")
    check(laptopCards.height == 158 && laptopCards.header == 28 && laptopCards.font == 12 && laptopCards.icon == 16 && laptopCards.ring == 2
          && laptopCards.gap == 19 && laptopCards.pad == 41, "alt-tab scales to the screen but keeps text readable")
    check(CardMetrics.taskView(visibleHeight: 875).height <= CardMetrics.altTab(visibleHeight: 875).height
          && CardMetrics.taskView(visibleHeight: 875).header == 28 && CardMetrics.taskView(visibleHeight: 875).gap == 8, "task view cards no bigger than alt-tab's")
    check(altTabOrder([1, 2, 3, 4], zOrder: [9, 3, 1]) == [3, 1, 2, 4], "alt-tab: front to back, then the rest in order")
    check(menuIconCount([MenuEntry("Cut", glyph: 1) {}, MenuEntry("Copy", glyph: 2) {}, MenuEntry("Open") {}, MenuEntry("X", glyph: 3) {}]) == 2
          && menuIconCount([.separator, MenuEntry("Cut", glyph: 1) {}]) == 0, "menu icon row is only the leading glyph entries")
    var gregorian = Calendar(identifier: .gregorian)
    gregorian.timeZone = TimeZone(identifier: "UTC")!
    gregorian.firstWeekday = 2
    let grid = monthGrid(Date(timeIntervalSince1970: 1_796_083_200), calendar: gregorian)   // December 2026
    check(grid.count == 42 && gregorian.component(.day, from: grid[0]) == 30 && gregorian.component(.day, from: grid[1]) == 1, "calendar grid")

    // Eight buttons side by side inside a bar: each click must find its own.
    let barWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 40), styleMask: .borderless, backing: .buffered, defer: false)
    let whole = RegionView(frame: NSRect(x: 0, y: 0, width: 400, height: 40))
    let buttons = (0..<8).map { RegionView(frame: NSRect(x: $0 * 48, y: 0, width: 48, height: 40)) }
    for view in [whole] + buttons {
        barWindow.contentView!.addSubview(view)
        RegionView.register(view)
    }
    check((0..<8).allSatisfy { RegionView.region(at: NSPoint(x: $0 * 48 + 20, y: 20), in: barWindow) === buttons[$0] }
          && RegionView.region(at: NSPoint(x: 395, y: 20), in: barWindow) === whole, "right-click finds the thing under the pointer")

    check(keyboardCodes(language: "en", layoutID: "com.apple.keylayout.British", region: "US") == ("ENG", "UK")
          && keyboardCodes(language: "en", layoutID: "com.apple.keylayout.ABC", region: "GB") == ("ENG", "US")
          && keyboardCodes(language: "fr", layoutID: "com.apple.keylayout.French", region: "FR") == ("FRA", "FR"), "keyboard indicator codes")
    check(bestFirst(["Boot Camp", "Image Capture", "Calendar"], "ca") { $0 } == ["Calendar", "Boot Camp", "Image Capture"], "best match comes first")
    // A bright blue wallpaper must come out as Mica's deep navy, at an eighth of the screen's size.
    let mica = micaImage(CIImage(color: CIColor(red: 0, green: 100.0 / 255, blue: 200.0 / 255)).cropped(to: CGRect(x: 0, y: 0, width: 256, height: 144)),
                         screen: CGSize(width: 1920, height: 1080))
    let micaDot = mica.map { NSBitmapImageRep(cgImage: $0) }
    var rgb = [Int](repeating: 0, count: 4)
    micaDot?.getPixel(&rgb, atX: 120, y: 67)
    check(mica?.width == 240 && mica?.height == 135 && rgb[0] < 3 && abs(rgb[1] - 26) < 4 && abs(rgb[2] - 58) < 4, "mica darkens the wallpaper to navy")
    let focus = FocusSession()
    focus.step(-10)
    let shortest = focus.minutes
    focus.step(100)
    check(shortest == 5 && focus.minutes == 240, "focus length stays between five minutes and four hours")
    check(NowPlaying.track(["Player State": "Playing", "Name": "Song", "Artist": "Band"], from: "x") == .init(title: "Song", artist: "Band", bundleID: "x", playing: true)
          && NowPlaying.track(["Player State": "Stopped", "Name": "Song"], from: "x") == nil, "now playing reads a player's announcement")
    check(weatherURL(latitude: 51.5074, longitude: -0.1278).query?.hasPrefix("latitude=51.5&longitude=-0.1&") == true, "weather sends only a rough location")
    check(Weather.decode(Data(#"{"current":{"temperature_2m":9.4,"weather_code":3,"is_day":0}}"#.utf8)) == .init(temperature_2m: 9.4, weather_code: 3, is_day: 0)
          && weatherLook(3, day: false).text == "Mostly cloudy" && Weather.decode(Data("oops".utf8)) == nil, "weather reply is read")
    UserDefaults.standard.set("win11", forKey: "theme")
    check(isWindows11 && barHeight == 48, "windows 11 theme")
    UserDefaults.standard.removeObject(forKey: "theme")
    check(!isWindows11 && barHeight == 40, "windows 10 is the default")

    let recentDir = files.temporaryDirectory.appendingPathComponent("win10-recent-\(getpid())")
    try? files.createDirectory(at: recentDir.appendingPathComponent("folder"), withIntermediateDirectories: true)
    for (name, age) in [("old.txt", 300.0), ("new.txt", 10.0), ("mid.txt", 100.0)] {
        let file = recentDir.appendingPathComponent(name)
        try? Data().write(to: file)
        try? files.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: file.path)
    }
    check(recentFiles(in: [recentDir], limit: 2).map(\.url.lastPathComponent) == ["new.txt", "mid.txt"], "recommended is newest files first")
    check(recentFiles(in: [recentDir], limit: 2, hiding: [recentFiles(in: [recentDir], limit: 1)[0].url.path]).map(\.url.lastPathComponent) == ["mid.txt", "old.txt"]
          && files.fileExists(atPath: recentDir.appendingPathComponent("new.txt").path), "removed file is replaced, not deleted")
    try? files.removeItem(at: recentDir)

    check(barRepair(fullScreen: false, onScreen: false, startOpen: false) == true && barRepair(fullScreen: false, onScreen: true, startOpen: false) == nil
          && barRepair(fullScreen: true, onScreen: true, startOpen: false) == false && barRepair(fullScreen: true, onScreen: true, startOpen: true) == nil
          && barRepair(fullScreen: true, onScreen: false, startOpen: false) == nil, "missing bar is put back")
    check(edgeReveal(height: 0, shown: false, menuOpen: false, bar: 48) == true && edgeReveal(height: 5, shown: false, menuOpen: false, bar: 48) == nil
          && edgeReveal(height: 30, shown: true, menuOpen: false, bar: 48) == nil && edgeReveal(height: 60, shown: true, menuOpen: false, bar: 48) == false
          && edgeReveal(height: 60, shown: true, menuOpen: true, bar: 48) == nil, "full-screen bar reveal")
    check(hiddenFrame(NSRect(x: 0, y: 60, width: 100, height: 300), from: .up, screen: NSRect(x: 0, y: 0, width: 800, height: 600)).maxY == barHeight
          && hiddenFrame(NSRect(x: 500, y: 60, width: 100, height: 300), from: .right, screen: NSRect(x: 0, y: 0, width: 800, height: 600)).minX == 800, "slide start positions")
    let laptop = NSRect(x: 0, y: 0, width: 800, height: 600), left = NSRect(x: -900, y: 0, width: 900, height: 600)
    check(spills(NSRect(x: -312, y: 60, width: 300, height: 400), screen: left, others: [laptop, left])
          && !spills(NSRect(x: 488, y: 60, width: 300, height: 400), screen: laptop, others: [laptop, left]), "side slide next to another monitor")
    let glidePath = ramp(from: 0.25, to: 0.5, steps: 12)
    check(glidePath.count == 12 && glidePath.last == 0.5 && glidePath == glidePath.sorted() && glidePath[0] > 0.25, "smooth brightness steps")
    // Distances left, out of 380pt, at 50, 100, 150 and 200ms into the recording's slide.
    check(zip([0.1, 0.15, 0.2, 0.25], [105.0, 59, 20, 2]).allSatisfy { abs(380 * (1 - windowsEase($0 / 0.3)) - $1) < 15 }, "toast arrives as Windows does")
    check(sineEase(0, entering: true) == 0 && abs(sineEase(1, entering: true) - 1) < 0.001 && abs(sineEase(0.5, entering: true) + sineEase(0.5, entering: false) - 1) < 0.001, "slide easing")
    let up = slideWindow(NSRect(x: 0, y: barHeight + 12, width: 100, height: 300), from: .up, screen: NSRect(x: 0, y: 0, width: 800, height: 600))
    check(up.minY == barHeight && up.height == 312, "slide up is clipped at the taskbar")
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(identifier: "UTC")!
    let noon = Date(timeIntervalSince1970: 1_000_000 * 86400 / 1000 * 1000 + 43200)
    let at = { (ago: TimeInterval) in recentLabel(noon - ago, now: noon, calendar: utc) }
    check(at(5) == "Just now" && at(660) == "11m ago" && at(7200) == "2h ago" && at(86400) == "Yesterday at 12:00" && at(5 * 86400).count <= 6, "recommended dates")
    check(Updater.isNewer("1.10", than: "1.9") && !Updater.isNewer("1.0", than: "1.0") && !Updater.isNewer("0.9", than: "1.0"), "update versions")
    check(!Updater.signedLikeUs(URL(fileURLWithPath: "/System/Applications/TextEdit.app")), "an update signed by someone else is refused")
    check(windowsCategory("public.app-category.developer-tools") == "Developer Tools" && windowsCategory("public.app-category.puzzle-games") == "Games"
          && windowsCategory(nil) == "Other", "start categories")
    check(titleBarRoom(CGRect(x: 0, y: 40, width: 500, height: 400), top: 38) == CGRect(x: 0, y: 70, width: 500, height: 370)
          && titleBarRoom(CGRect(x: 0, y: 70, width: 500, height: 400), top: 38) == nil, "room for a title bar")

    let apps = ["Calculator", "Calendar", "Safari"]
    check(matches(apps, "cal") { $0 } == ["Calculator", "Calendar"], "search by prefix")
    check(matches(apps, "FAR") { $0 } == ["Safari"], "search ignores case")
    check(matches(apps, "") { $0 } == apps, "empty search lists all")

    let overlayView = PeopleTBOverlayView(frame: NSRect(x: 0, y: 0, width: 1000, height: 216))
    overlayView.overlap = 46
    overlayView.pets = [PeopleTBPet(id: "a", character: "one", position: 0.5)]
    let headRect = overlayView.headRect(for: overlayView.pets[0])
    check(headRect.midX == 500 && headRect.minY == 46, "pet head rect centred and sitting on the overlap")
    check(overlayView.hitPet(at: NSPoint(x: 500, y: 120))?.id == "a", "hit test finds the pet over its own head")
    check(overlayView.hitPet(at: NSPoint(x: 10, y: 120)) == nil, "hit test finds nothing far from any pet")

    let petsBackup = PeopleTBSettings.shared.pets, enabledBackup = PeopleTBSettings.shared.enabled
    PeopleTBSettings.shared.pets = []
    PeopleTBSettings.shared.add("one")
    PeopleTBSettings.shared.add("two")
    check(PeopleTBSettings.shared.pets.count == 2 && PeopleTBSettings.shared.pets[0].position != PeopleTBSettings.shared.pets[1].position,
          "added pets get distinct positions instead of stacking")
    let firstID = PeopleTBSettings.shared.pets[0].id
    PeopleTBSettings.shared.setPosition(id: firstID, position: 5)
    check(PeopleTBSettings.shared.pets[0].position == 1, "position is clamped to 0...1")
    PeopleTBSettings.shared.remove(id: firstID)
    check(PeopleTBSettings.shared.pets.count == 1, "remove works")
    PeopleTBSettings.shared.pets = petsBackup
    PeopleTBSettings.shared.enabled = enabledBackup
    check(peopleTBCharacterName("one") == "One" && peopleTBCharacters(in: ["peopletb-b.png", "peopletb-hand-left.png", "peopletb-a.png", "x.png"]) == ["a", "b"],
          "character names come from the picture files")
}
