import AppKit
import SwiftUI

/// The track Spotify or Music last announced. Both broadcast changes to any app, so no permission
/// is needed. shortcut: only these two, and nothing until their first change after we start.
final class NowPlaying: ObservableObject {
    static let shared = NowPlaying()
    struct Track: Equatable { let title: String, artist: String, bundleID: String; let playing: Bool }
    @Published var track: Track?

    private init() {
        for (name, bundleID) in [("com.spotify.client.PlaybackStateChanged", "com.spotify.client"), ("com.apple.Music.playerInfo", "com.apple.Music")] {
            DistributedNotificationCenter.default().addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] note in
                self?.track = Self.track(note.userInfo ?? [:], from: bundleID)
            }
        }
    }

    static func track(_ info: [AnyHashable: Any], from bundleID: String) -> Track? {
        guard let state = info["Player State"] as? String, state != "Stopped", let title = info["Name"] as? String else { return nil }
        return Track(title: title, artist: info["Artist"] as? String ?? "", bundleID: bundleID, playing: state == "Playing")
    }

    /// nil once the player has quit.
    var current: Track? {
        track.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0.bundleID).isEmpty ? nil : $0 }
    }
}

/// The keyboard's play (16), next (17) and previous (18) keys.
private func pressMediaKey(_ key: Int) {
    for down in [0xA, 0xB] {
        NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(down << 8)), timestamp: 0,
                           windowNumber: 0, context: nil, subtype: 8, data1: key << 16 | down << 8, data2: -1)?.cgEvent?.post(tap: .cghidEventTap)
    }
}

/// Windows 11's media card, above quick settings.
struct MediaCard: View {
    @ObservedObject var playing = NowPlaying.shared

    var body: some View {
        let track = playing.track
        let app = track.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.bundleID) }
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if let app { Image(nsImage: appIcon(app)).resizable().frame(width: 18, height: 18) }
                Text(app?.deletingPathExtension().lastPathComponent ?? "")
                Spacer()
            }
            .frame(height: 20).padding(.top, 16)
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(track?.title ?? "").font(Theme.font(14)).fontWeight(.semibold).lineLimit(1)
                    Text(track?.artist ?? "").lineLimit(1)
                }
                Spacer(minLength: 0)
                if let app { Image(nsImage: appIcon(app)).resizable().frame(width: 58, height: 58) }
            }
            .frame(height: 58).padding(.top, 9)
            HStack(spacing: 30) {
                key("Previous", 0xF8AC, "backward.end.fill", 18)
                key(track?.playing == true ? "Pause" : "Play", track?.playing == true ? 0xF8AE : 0xF5B0, track?.playing == true ? "pause.fill" : "play.fill", 16)
                key("Next", 0xF8AD, "forward.end.fill", 17)
            }
            .padding(.top, 16)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24)
        .frame(width: 360, height: 178)
        .buttonStyle(.plain)
        .font(Theme.font(12))
        .foregroundStyle(.white)
        .background(Theme.panel)
    }

    private func key(_ label: String, _ code: Int, _ symbol: String, _ key: Int) -> some View {
        Button { pressMediaKey(key) } label: {
            Glyph(code: code, fallback: symbol, size: 16).frame(width: 36, height: 32).hoverFill()
        }
        .accessibilityLabel(label)
    }
}
