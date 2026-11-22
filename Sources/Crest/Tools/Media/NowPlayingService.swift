import SwiftUI
import AppKit
import CoreImage
import ImageIO

// MARK: - Model

enum MediaSource: String, CaseIterable, Codable {
    case spotify, music

    var bundleID: String {
        switch self {
        case .spotify: "com.spotify.client"
        case .music: "com.apple.Music"
        }
    }

    var displayName: String {
        switch self {
        case .spotify: "Spotify"
        case .music: "Music"
        }
    }

    var tint: Color {
        switch self {
        case .spotify: Color(red: 0.12, green: 0.84, blue: 0.38)
        case .music: Color(red: 0.98, green: 0.24, blue: 0.36)
        }
    }

    var isInstalled: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil }

    var isRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty }

    var supportsRepeatOne: Bool { self == .music }
}

enum MediaRepeatMode: String, Equatable {
    case off, all, one
}

struct NowPlayingTrack: Equatable {
    var id: String
    var title: String
    var artist: String
    var album: String
    var duration: Double          // seconds; 0 when unknown (radio, streams)
    var position: Double          // seconds at `positionDate`
    var positionDate: Date
    var isPlaying: Bool
    var source: MediaSource
    var shuffle: Bool?
    var repeatMode: MediaRepeatMode?
    var volume: Double            // 0...1

    /// Interpolated playback position, so views can tick smoothly between polls.
    func elapsed(at date: Date = Date()) -> Double {
        let raw = isPlaying ? position + date.timeIntervalSince(positionDate) : position
        return duration > 0 ? min(max(raw, 0), duration) : max(raw, 0)
    }

    func progress(at date: Date = Date()) -> Double {
        duration > 0 ? elapsed(at: date) / duration : 0
    }

    /// Everything except the clock-driven position.
    func sameState(as o: NowPlayingTrack) -> Bool {
        id == o.id && title == o.title && artist == o.artist && album == o.album && duration == o.duration
            && isPlaying == o.isPlaying && source == o.source && shuffle == o.shuffle
            && repeatMode == o.repeatMode && abs(volume - o.volume) < 0.005
    }
}

// MARK: - AppleScript runner

/// Compiles and caches scripts; every call happens on the service's serial queue.
final class MediaScriptRunner {
    struct Failure: Error { let code: Int; let message: String }
    private var cache: [String: NSAppleScript] = [:]

    func run(_ source: String, cache shouldCache: Bool = true) -> Result<NSAppleEventDescriptor, Failure> {
        let script: NSAppleScript
        if let hit = cache[source] {
            script = hit
        } else {
            guard let s = NSAppleScript(source: source) else { return .failure(Failure(code: -1, message: "compile")) }
            script = s
            if shouldCache { cache[source] = s }
        }
        var err: NSDictionary?
        let result = script.executeAndReturnError(&err)
        if let err {
            let code = err[NSAppleScript.errorNumber] as? Int ?? -1
            let msg = err[NSAppleScript.errorMessage] as? String ?? ""
            return .failure(Failure(code: code, message: msg))
        }
        return .success(result)
    }
}

// MARK: - Service

/// Reads and controls Spotify / Apple Music through AppleScript. Shared by Home, Now Playing
/// and the closed-notch live activity. Never launches a player: apps are only scripted while running.
final class NowPlayingService: ObservableObject {
    static let shared = NowPlayingService()

    @Published private(set) var track: NowPlayingTrack?
    @Published private(set) var artwork: NSImage?
    @Published private(set) var accent: Color = Palette.purple
    /// The user declined Automation access for a player.
    @Published private(set) var automationDenied: MediaSource?

    private let queue = DispatchQueue(label: "crest.nowplaying", qos: .userInitiated)
    private let runner = MediaScriptRunner()
    private var generation = 0                    // queue-confined
    private var started = false
    private var lastSource: MediaSource?          // queue-confined
    private var artworkKey: String?               // main-confined
    private var artworkCache: [String: NSImage] = [:]
    private var artworkOrder: [String] = []
    private var pendingOptimistic: Date?          // main-confined; ignore stale polls right after a command

    func start() {
        guard !started else { return }
        started = true
        let dnc = DistributedNotificationCenter.default()
        for name in ["com.spotify.client.PlaybackStateChanged", "com.apple.Music.playerInfo", "com.apple.iTunes.playerInfo"] {
            dnc.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                self?.refreshNow()
            }
        }
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      MediaSource.allCases.contains(where: { $0.bundleID == app.bundleIdentifier }) else { return }
                // Give a terminating app a moment to disappear from the running list.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self?.refreshNow() }
            }
        }
        refreshNow()
    }

    /// Restarts the poll loop immediately (used after commands and player notifications).
    func refreshNow() {
        queue.async {
            self.generation += 1
            self.poll(generation: self.generation)
        }
    }

    // MARK: Polling

    private func poll(generation gen: Int) {
        guard gen == generation else { return }
        let snapshot = readState()
        DispatchQueue.main.async { self.apply(snapshot) }
        let interval: Double
        if let s = snapshot {
            interval = s.isPlaying ? 1.0 : 2.5
        } else {
            interval = MediaSource.allCases.contains(where: \.isRunning) ? 3 : 5
        }
        queue.asyncAfter(deadline: .now() + interval) { [weak self] in self?.poll(generation: gen) }
    }

    /// Picks the player to show: a playing one wins, then the last one shown, then any paused one.
    private func readState() -> NowPlayingTrack? {
        let running = MediaSource.allCases.filter { $0.isRunning }
        guard !running.isEmpty else { lastSource = nil; return nil }
        var states: [NowPlayingTrack] = []
        for src in running {
            if let t = read(src) { states.append(t) }
        }
        let chosen = states.first(where: \.isPlaying)
            ?? states.first(where: { $0.source == lastSource })
            ?? states.first
        lastSource = chosen?.source
        return chosen
    }

    private func read(_ src: MediaSource) -> NowPlayingTrack? {
        let script: String
        switch src {
        case .spotify:
            script = """
            tell application id "com.spotify.client"
                set vState to player state as string
                if vState is "stopped" then return {"stopped"}
                set vTrack to current track
                set vArt to ""
                try
                    set vArt to artwork url of vTrack
                end try
                set vShuffle to false
                try
                    set vShuffle to shuffling
                end try
                set vRepeat to false
                try
                    set vRepeat to repeating
                end try
                return {vState, name of vTrack, artist of vTrack, album of vTrack, (duration of vTrack) / 1000, player position, id of vTrack, vShuffle, vRepeat as string, sound volume, vArt}
            end tell
            """
        case .music:
            script = """
            tell application id "com.apple.Music"
                set vState to player state as string
                if vState is "stopped" then return {"stopped"}
                set vTrack to current track
                set vDur to 0
                try
                    set vDur to duration of vTrack
                end try
                set vAlbum to ""
                try
                    set vAlbum to album of vTrack
                end try
                set vArtist to ""
                try
                    set vArtist to artist of vTrack
                end try
                set vID to ""
                try
                    set vID to persistent ID of vTrack
                end try
                set vShuffle to false
                try
                    set vShuffle to shuffle enabled
                end try
                set vRepeat to "off"
                try
                    set vRepeat to song repeat as string
                end try
                set vPos to 0
                try
                    set vPos to player position
                end try
                return {vState, name of vTrack, vArtist, vAlbum, vDur, vPos, vID, vShuffle, vRepeat, sound volume, ""}
            end tell
            """
        }
        switch runner.run(script) {
        case .failure(let f):
            if f.code == -1743 || f.code == -1744 {
                DispatchQueue.main.async { self.automationDenied = src }
            }
            return nil
        case .success(let d):
            DispatchQueue.main.async { if self.automationDenied == src { self.automationDenied = nil } }
            guard d.numberOfItems >= 10 else { return nil }
            let state = d.atIndex(1)?.stringValue ?? ""
            guard state == "playing" || state == "paused" else { return nil }
            let title = d.atIndex(2)?.stringValue ?? ""
            let id = d.atIndex(7)?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? "\(title)-\(d.atIndex(3)?.stringValue ?? "")"
            let rpString = (d.atIndex(9)?.stringValue ?? "off").lowercased()
            let repeatMode: MediaRepeatMode
            switch rpString {
            case "true", "all": repeatMode = .all
            case "one": repeatMode = .one
            default: repeatMode = .off
            }
            var t = NowPlayingTrack(
                id: id,
                title: title.isEmpty ? "Unknown Title" : title,
                artist: d.atIndex(3)?.stringValue ?? "",
                album: d.atIndex(4)?.stringValue ?? "",
                duration: max(0, d.atIndex(5)?.doubleValue ?? 0),
                position: max(0, d.atIndex(6)?.doubleValue ?? 0),
                positionDate: Date(),
                isPlaying: state == "playing",
                source: src,
                shuffle: d.atIndex(8)?.booleanValue ?? false,
                repeatMode: repeatMode,
                volume: min(max((d.atIndex(10)?.doubleValue ?? 50) / 100, 0), 1))
            if t.duration > 0, t.position > t.duration { t.position = t.duration }
            artworkURLs[id] = d.atIndex(11)?.stringValue
            return t
        }
    }

    private var artworkURLs: [String: String?] = [:] // queue-confined

    // MARK: Applying state (main)

    private func apply(_ new: NowPlayingTrack?) {
        // Right after an optimistic command, trust local state for a beat.
        if let p = pendingOptimistic, Date().timeIntervalSince(p) < 1.2, new?.id == track?.id { return }
        pendingOptimistic = nil

        guard let new else {
            if track != nil {
                withAnimation(.snappy(duration: 0.25)) { track = nil; artwork = nil }
                artworkKey = nil
                LiveActivityCenter.shared.nowPlaying = nil
            }
            return
        }
        if let old = track, old.sameState(as: new), abs(old.elapsed() - new.position) < 1.5 {
            // Nothing meaningful changed; keep the interpolating clock.
        } else {
            track = new
        }
        let key = "\(new.source.rawValue):\(new.id)"
        if key != artworkKey {
            artworkKey = key
            loadArtwork(for: new, key: key)
        }
        publishLiveActivity()
    }

    private func publishLiveActivity() {
        guard let t = track else { LiveActivityCenter.shared.nowPlaying = nil; return }
        let activity = LiveActivityCenter.NowPlayingActivity(artwork: artwork, isPlaying: t.isPlaying, title: t.title)
        if LiveActivityCenter.shared.nowPlaying != activity {
            LiveActivityCenter.shared.nowPlaying = activity
        }
    }

    // MARK: Artwork

    private func loadArtwork(for t: NowPlayingTrack, key: String) {
        if let hit = artworkCache[key] { setArtwork(hit, key: key); return }
        // Keep the old cover visible until the new one lands, unless the source changed.
        queue.async {
            switch t.source {
            case .spotify:
                let urlString = self.artworkURLs[t.id] ?? nil
                if let s = urlString, let url = URL(string: s) {
                    self.download(url, key: key)
                } else {
                    self.searchITunes(t, key: key)
                }
            case .music:
                let script = """
                tell application id "com.apple.Music"
                    try
                        return raw data of artwork 1 of current track
                    end try
                    try
                        return data of artwork 1 of current track
                    end try
                    return ""
                end tell
                """
                guard t.source.isRunning else { return }
                if case .success(let d) = self.runner.run(script), d.data.count > 100, let img = Self.decodeArtwork(d.data) {
                    DispatchQueue.main.async { self.setArtwork(img, key: key) }
                } else {
                    self.searchITunes(t, key: key)
                }
            }
        }
    }

    private func download(_ url: URL, key: String) {
        URLSession.shared.dataTask(with: url) { data, _, _ in
            guard let data, let img = Self.decodeArtwork(data) else { return }
            DispatchQueue.main.async { self.setArtwork(img, key: key) }
        }.resume()
    }

    /// Fallback for tracks without embedded artwork (Apple Music streams, podcasts).
    private func searchITunes(_ t: NowPlayingTrack, key: String) {
        var c = URLComponents(string: "https://itunes.apple.com/search")!
        c.queryItems = [
            .init(name: "term", value: "\(t.artist) \(t.title)"),
            .init(name: "entity", value: "song"),
            .init(name: "limit", value: "1"),
        ]
        guard let url = c.url else { return }
        DispatchQueue.main.async { if self.artworkKey == key { self.artwork = nil; self.publishLiveActivity() } }
        URLSession.shared.dataTask(with: url) { data, _, _ in
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let first = (json["results"] as? [[String: Any]])?.first,
                  let art = first["artworkUrl100"] as? String,
                  let big = URL(string: art.replacingOccurrences(of: "100x100", with: "600x600")) else { return }
            self.download(big, key: key)
        }.resume()
    }

    private func setArtwork(_ img: NSImage, key: String) {
        if artworkCache[key] == nil {
            artworkCache[key] = img
            artworkOrder.append(key)
            if artworkOrder.count > 24 { artworkCache[artworkOrder.removeFirst()] = nil }
        }
        guard key == artworkKey else { return }
        withAnimation(.easeOut(duration: 0.25)) {
            artwork = img
            accent = Self.accentColor(for: img)
        }
        publishLiveActivity()
    }

    private static let ciContext = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])

    /// Decodes cover art straight to at most 640 px (sharp at the largest size Crest shows it).
    /// Embedded Apple Music art can be 3000 px or more, about 36 MB per cover if decoded in full.
    static func decodeArtwork(_ data: Data) -> NSImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 640,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    /// Average colour of the cover, nudged bright and saturated enough to read on black.
    static func accentColor(for image: NSImage) -> Color {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return Palette.purple }
        let ci = CIImage(cgImage: cg)
        guard let filter = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: ci, kCIInputExtentKey: CIVector(cgRect: ci.extent)]),
              let out = filter.outputImage else { return Palette.purple }
        var px = [UInt8](repeating: 0, count: 4)
        ciContext.render(out, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        let ns = NSColor(srgbRed: CGFloat(px[0]) / 255, green: CGFloat(px[1]) / 255, blue: CGFloat(px[2]) / 255, alpha: 1)
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ns.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        if s < 0.12 { return Color(white: 0.85) }
        return Color(hue: Double(h), saturation: Double(min(max(s * 1.25, 0.45), 0.8)), brightness: Double(max(b, 0.82)))
    }

    // MARK: Commands

    private func send(_ body: String, to src: MediaSource, refresh: Bool = true) {
        queue.async {
            guard src.isRunning else { return }
            _ = self.runner.run("tell application id \"\(src.bundleID)\"\n\(body)\nend tell", cache: !body.contains("position") && !body.contains("volume"))
            if refresh {
                self.queue.asyncAfter(deadline: .now() + 0.25) {
                    self.generation += 1
                    self.poll(generation: self.generation)
                }
            }
        }
    }

    private func optimistic(_ change: (inout NowPlayingTrack) -> Void) {
        guard var t = track else { return }
        t.position = t.elapsed()
        t.positionDate = Date()
        change(&t)
        withAnimation(.snappy(duration: 0.2)) { track = t }
        pendingOptimistic = Date()
        publishLiveActivity()
    }

    func togglePlayPause() {
        guard let t = track else { return }
        optimistic { $0.isPlaying.toggle() }
        send("playpause", to: t.source)
    }

    func next() {
        guard let t = track else { return }
        send("next track", to: t.source)
    }

    func previous() {
        guard let t = track else { return }
        switch t.source {
        case .music: send("back track", to: .music)
        case .spotify:
            if t.elapsed() > 3 {
                seek(to: 0)
            } else {
                send("previous track", to: .spotify)
            }
        }
    }

    func seek(to seconds: Double) {
        guard let t = track else { return }
        let target = t.duration > 0 ? min(max(seconds, 0), t.duration - 0.5) : max(seconds, 0)
        optimistic { $0.position = target }
        send(String(format: "set player position to %.2f", target), to: t.source)
    }

    func setVolume(_ value: Double) {
        guard let t = track else { return }
        let v = min(max(value, 0), 1)
        let level = Int((v * 100).rounded())
        guard level != Int((t.volume * 100).rounded()) else { return }
        optimistic { $0.volume = v }
        send("set sound volume to \(level)", to: t.source, refresh: false)
    }

    func toggleShuffle() {
        guard let t = track else { return }
        let new = !(t.shuffle ?? false)
        optimistic { $0.shuffle = new }
        switch t.source {
        case .spotify: send("set shuffling to \(new)", to: .spotify)
        case .music: send("set shuffle enabled to \(new)", to: .music)
        }
    }

    func cycleRepeat() {
        guard let t = track else { return }
        let current = t.repeatMode ?? .off
        let new: MediaRepeatMode
        switch t.source {
        case .spotify: new = current == .off ? .all : .off
        case .music: new = current == .off ? .all : (current == .all ? .one : .off)
        }
        optimistic { $0.repeatMode = new }
        switch t.source {
        case .spotify: send("set repeating to \(new != .off)", to: .spotify)
        case .music: send("set song repeat to \(new.rawValue)", to: .music)
        }
    }

    /// Brings the source app forward (used by the source badge).
    func openSourceApp(_ src: MediaSource? = nil) {
        guard let s = src ?? track?.source,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: s.bundleID) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    func openAutomationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }
}
