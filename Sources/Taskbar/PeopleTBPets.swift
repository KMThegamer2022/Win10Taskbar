import AppKit
import Combine
import SwiftUI

// PeopleTB add-on: little character pals that hook onto the top edge of this taskbar, the same way
// they cling onto a real Windows taskbar in the Electron app (github.com/KMThegamer2022/PeopleTB)
// this is ported from. Independent of Bar above - only reads barHeight/screen geometry, never
// touches the bar's own state, and can be fully switched off from Settings without quitting the
// taskbar app itself.

// The pictures are of real people, so they live on this Mac only: never in the source or in a release.
let peopleTBFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Win10Taskbar/Pets")
func peopleTBImage(_ name: String) -> NSImage? { NSImage(contentsOf: peopleTBFolder.appendingPathComponent("peopletb-\(name).png")) }
/// The characters there are pictures for; the hands are drawn with every one.
func peopleTBCharacters(in files: [String]) -> [String] {
    files.filter { $0.hasPrefix("peopletb-") && $0.hasSuffix(".png") && !$0.hasPrefix("peopletb-hand-") }
        .map { String($0.dropFirst(9).dropLast(4)) }.sorted()
}
let peopleTBCharacterIDs = peopleTBCharacters(in: (try? FileManager.default.contentsOfDirectory(atPath: peopleTBFolder.path)) ?? [])
func peopleTBCharacterName(_ id: String) -> String { id.isEmpty ? id : id.prefix(1).uppercased() + id.dropFirst() }

struct PeopleTBPet: Codable, Equatable, Identifiable {
    var id: String
    var character: String
    var position: CGFloat   // 0...1 fraction of the screen's width
}

final class PeopleTBSettings: ObservableObject {
    static let shared = PeopleTBSettings()
    private let enabledKey = "peopleTBEnabled"
    private let petsKey = "peopleTBPets"

    @Published var enabled: Bool { didSet { UserDefaults.standard.set(enabled, forKey: enabledKey) } }
    @Published var pets: [PeopleTBPet] { didSet { save() } }

    private init() {
        enabled = UserDefaults.standard.object(forKey: enabledKey) == nil ? true : UserDefaults.standard.bool(forKey: enabledKey)
        if let data = UserDefaults.standard.data(forKey: petsKey), let decoded = try? JSONDecoder().decode([PeopleTBPet].self, from: data) {
            pets = decoded
        } else {
            pets = []
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(pets) { UserDefaults.standard.set(data, forKey: petsKey) }
    }

    /// Spreads new pets out a little instead of stacking them all dead centre.
    func add(_ character: String) {
        let offsets: [CGFloat] = [0, 0.08, -0.08, 0.16, -0.16, 0.24, -0.24, 0.32, -0.32, 0.4]
        var position: CGFloat = 0.5
        for o in offsets {
            let p = 0.5 + o
            if !pets.contains(where: { abs($0.position - p) < 0.03 }) { position = p; break }
        }
        pets.append(PeopleTBPet(id: UUID().uuidString, character: character, position: position))
    }

    func remove(id: String) { pets.removeAll { $0.id == id } }

    func setPosition(id: String, position: CGFloat) {
        guard let i = pets.firstIndex(where: { $0.id == id }) else { return }
        pets[i].position = min(1, max(0, position))
    }
}

/// Draws every pet hooking over the bottom edge of its own frame (which sits `overlap` points below
/// the taskbar's top edge - see PeopleTBOverlay.layout). Never itself decides what is clickable: the
/// owning panel's `ignoresMouseEvents` is toggled from outside, exactly like the Electron app's own
/// hover-driven `ignoreMouse` IPC call, so the rest of the taskbar and desktop stay fully clickable.
final class PeopleTBOverlayView: NSView {
    var pets: [PeopleTBPet] = [] { didSet { needsDisplay = true } }
    var overlap: CGFloat = 46
    var onMove: ((String, CGFloat) -> Void)?
    var onRemove: ((String) -> Void)?

    private let headSize: CGFloat = 150
    private let handSize = CGSize(width: 108, height: 66)
    private var dragID: String?
    private var dragStartX: CGFloat = 0
    private var dragStartPos: CGFloat = 0

    private static let headImages: [String: NSImage] = Dictionary(uniqueKeysWithValues: peopleTBCharacterIDs.compactMap { id in
        peopleTBImage(id).map { (id, $0) }
    })
    private static let handLeft = peopleTBImage("hand-left")
    private static let handRight = peopleTBImage("hand-right")

    func headRect(for pet: PeopleTBPet) -> NSRect {
        let cx = pet.position * bounds.width
        return NSRect(x: cx - headSize / 2, y: overlap, width: headSize, height: headSize)
    }

    /// Used both for hit-testing here and by PeopleTBOverlay to decide whether to let clicks through.
    func hitPet(at point: NSPoint) -> PeopleTBPet? {
        pets.first { headRect(for: $0).insetBy(dx: -10, dy: -10).contains(point) }
    }

    override func draw(_ dirtyRect: NSRect) {
        for pet in pets {
            let rect = headRect(for: pet)
            if let left = Self.handLeft {
                left.draw(in: NSRect(x: rect.minX - handSize.width * 0.42, y: 0, width: handSize.width, height: handSize.height))
            }
            if let right = Self.handRight {
                right.draw(in: NSRect(x: rect.maxX - handSize.width * 0.58, y: 0, width: handSize.width, height: handSize.height))
            }
            Self.headImages[pet.character]?.draw(in: rect)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let pet = hitPet(at: convert(event.locationInWindow, from: nil)) else { return }
        dragID = pet.id
        dragStartX = convert(event.locationInWindow, from: nil).x
        dragStartPos = pet.position
    }

    override func mouseDragged(with event: NSEvent) {
        guard let id = dragID, bounds.width > 0 else { return }
        let x = convert(event.locationInWindow, from: nil).x
        onMove?(id, dragStartPos + (x - dragStartX) / bounds.width)
    }

    override func mouseUp(with event: NSEvent) { dragID = nil }

    override func rightMouseDown(with event: NSEvent) {
        guard let pet = hitPet(at: convert(event.locationInWindow, from: nil)) else { return }
        let menu = NSMenu()
        let item = NSMenuItem(title: "Remove \(peopleTBCharacterName(pet.character))", action: #selector(removeFromMenu(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = pet.id
        menu.addItem(item)
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func removeFromMenu(_ item: NSMenuItem) {
        guard let id = item.representedObject as? String else { return }
        onRemove?(id)
    }
}

final class PeopleTBOverlay {
    static let shared = PeopleTBOverlay()
    private let settings = PeopleTBSettings.shared
    private var panels: [(screen: NSScreen, panel: NSPanel, view: PeopleTBOverlayView)] = []
    private var cancellables: Set<AnyCancellable> = []
    private var moveMonitors: [Any] = []
    private let overlap: CGFloat = 46
    private let above: CGFloat = 170
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        settings.$enabled.removeDuplicates().sink { [weak self] _ in self?.layout() }.store(in: &cancellables)
        settings.$pets.sink { [weak self] pets in self?.applyPets(pets) }.store(in: &cancellables)
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.layout() }
        moveMonitors = [
            NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in self?.updateIgnoring() },
            NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in self?.updateIgnoring(); return event },
        ].compactMap { $0 }
        layout()
    }

    private func layout() {
        panels.forEach { $0.panel.orderOut(nil) }
        panels = []
        guard settings.enabled else { return }
        panels = NSScreen.screens.map { screen in
            let frame = NSRect(x: screen.frame.minX, y: screen.frame.minY + barHeight - overlap, width: screen.frame.width, height: above + overlap)
            let view = PeopleTBOverlayView(frame: NSRect(origin: .zero, size: frame.size))
            view.overlap = overlap
            view.pets = settings.pets
            view.onMove = { [weak self] id, pos in self?.settings.setPosition(id: id, position: pos) }
            view.onRemove = { [weak self] id in self?.settings.remove(id: id) }
            let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = .statusBar
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true   // click-through by default; see updateIgnoring()
            panel.contentView = view
            panel.orderFrontRegardless()
            return (screen, panel, view)
        }
    }

    private func applyPets(_ pets: [PeopleTBPet]) {
        for (_, _, view) in panels { view.pets = pets }
    }

    /// Mirrors the Electron app's own hover-driven ignoreMouse toggle: the panel only accepts clicks
    /// while the pointer is actually over one of its pets, so everything else on screen stays usable.
    private func updateIgnoring() {
        guard settings.enabled else { return }
        let mouse = NSEvent.mouseLocation
        for (screen, panel, view) in panels {
            guard screen.frame.contains(mouse) else {
                if !panel.ignoresMouseEvents { panel.ignoresMouseEvents = true }
                continue
            }
            let local = NSPoint(x: mouse.x - panel.frame.minX, y: mouse.y - panel.frame.minY)
            let over = view.hitPet(at: local) != nil
            if panel.ignoresMouseEvents == over { panel.ignoresMouseEvents = !over }
        }
    }
}

/// Slots into the existing Settings window's Personalization page: one switch to turn the whole
/// add-on off (equivalent to quitting just this feature, without quitting the taskbar app), plus
/// add/remove for individual characters.
struct PeopleTBSettingsSection: View {
    @ObservedObject var settings = PeopleTBSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("PeopleTB").font(Theme.font(14))
            Toggle(isOn: $settings.enabled) {
                Text("Show PeopleTB pets on the taskbar").frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .padding(14)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))

            if settings.enabled {
                Text("Add a character").font(Theme.font(12)).foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 92))], alignment: .leading, spacing: 8) {
                    ForEach(peopleTBCharacterIDs, id: \.self) { id in
                        Button { settings.add(id) } label: {
                            Text(peopleTBCharacterName(id)).frame(maxWidth: .infinity).padding(.vertical, 6)
                        }
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                    }
                }

                if !settings.pets.isEmpty {
                    Text("On the taskbar now").font(Theme.font(12)).foregroundStyle(.secondary)
                    VStack(spacing: 6) {
                        ForEach(settings.pets) { pet in
                            HStack {
                                Text(peopleTBCharacterName(pet.character))
                                Spacer()
                                Button { settings.remove(id: pet.id) } label: {
                                    Glyph(code: 0xE8BB, fallback: "xmark", size: 10)
                                }
                                .accessibilityLabel("Remove \(peopleTBCharacterName(pet.character))")
                            }
                            .padding(.horizontal, 10).frame(height: 30)
                            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 5))
                        }
                    }
                }
            }
        }
    }
}
