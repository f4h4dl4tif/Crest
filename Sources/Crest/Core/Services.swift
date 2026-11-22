import Foundation
import Security
import UserNotifications
import AppKit
import SwiftUI

// MARK: - JSON persistence

/// Saves Codable values as JSON files in ~/Library/Application Support/Crest.
enum Store {
    static let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Crest", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// A subfolder (created on demand), e.g. Store.folder("Shelf").
    static func folder(_ name: String) -> URL {
        let dir = directory.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func load<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        let url = directory.appendingPathComponent(name + ".json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        return try? dec.decode(T.self, from: data)
    }

    static func save<T: Encodable>(_ value: T, to name: String) {
        let url = directory.appendingPathComponent(name + ".json")
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        guard let data = try? enc.encode(value) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

/// Coalesces rapid saves (typing in Notes, clipboard bursts) into one write.
final class Debouncer {
    private var work: DispatchWorkItem?
    private let delay: TimeInterval
    init(delay: TimeInterval = 0.5) { self.delay = delay }
    func run(_ block: @escaping () -> Void) {
        work?.cancel()
        let item = DispatchWorkItem(block: block)
        work = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }
}

// MARK: - Keychain

/// API keys and tokens live in the login Keychain, never in plain files.
enum Keychain {
    private static let service = "local.crest.Crest"

    static func get(_ account: String) -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func set(_ value: String?, for account: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        guard let value, !value.isEmpty, let data = value.data(using: .utf8) else { return }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
}

// MARK: - Notifications

enum Notifier {
    /// Shows banners even while Crest's panel is in front.
    private final class Presenter: NSObject, UNUserNotificationCenterDelegate {
        func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
            completionHandler([.banner, .sound])
        }
    }
    private static let presenter = Presenter()

    static func requestAuthorization() {
        UNUserNotificationCenter.current().delegate = presenter
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func post(title: String, body: String, sound: Bool = true) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if sound { content.sound = .default }
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }
}

// MARK: - Shell helper

enum Shell {
    /// Runs a command and returns stdout. Blocking; call off the main thread for slow commands.
    @discardableResult
    static func run(_ launchPath: String, _ args: [String]) -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: launchPath)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        do { try p.run() } catch { return (-1, "") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }
}

// MARK: - Live activities on the closed notch

/// Tools publish what should show on the closed notch (a running timer, music, a new sale).
/// The closed notch shows, in priority order: flash > timer > nowPlaying.
final class LiveActivityCenter: ObservableObject {
    static let shared = LiveActivityCenter()

    struct TimerActivity: Equatable {
        var symbol: String       // e.g. "timer", "stopwatch", "leaf"
        var tint: Color
        var endDate: Date?       // counting down to this date…
        var startDate: Date?     // …or counting up from this date (stopwatch)
        var pausedText: String?  // shown instead when paused
    }

    struct NowPlayingActivity: Equatable {
        var artwork: NSImage?
        var isPlaying: Bool
        var title: String
        static func == (a: Self, b: Self) -> Bool {
            a.isPlaying == b.isPlaying && a.title == b.title && a.artwork === b.artwork
        }
    }

    struct FlashActivity: Equatable {
        var id = UUID()
        var symbol: String
        var tint: Color
        var text: String
    }

    /// Slim level bar for volume / brightness / keyboard light key presses.
    struct HUDActivity: Equatable {
        var id = UUID()
        var symbol: String       // e.g. "speaker.wave.2.fill", "sun.max.fill"
        var value: Double        // 0...1
        var tint: Color = .white
        var muted = false
    }

    enum BannerIcon {
        case symbol(String, Color)
        case image(NSImage)
        case app(String)          // bundle identifier → app icon
    }

    /// A richer notice that drops slightly below the notch: calendar alerts, messages,
    /// a device connecting, charging. Optional action button (e.g. "Join").
    struct BannerActivity: Identifiable {
        var id = UUID()
        var icon: BannerIcon
        var title: String
        var subtitle: String?
        var trailing: String? = nil          // small right-side text, e.g. "82%" or "in 5 min"
        var progress: Double? = nil          // optional ring/bar 0...1 (battery level)
        var tint: Color = Palette.accent
        var actionTitle: String? = nil
        var action: (() -> Void)? = nil
        var duration: TimeInterval = 6
    }

    enum PrivacyIndicator: String, Hashable, CaseIterable { case camera, microphone }

    @Published var timer: TimerActivity?
    @Published var nowPlaying: NowPlayingActivity?
    @Published private(set) var flash: FlashActivity?
    @Published private(set) var hud: HUDActivity?
    @Published private(set) var banner: BannerActivity?
    /// Camera / microphone currently in use, with the app name when known ("" if unknown).
    @Published var privacy: [PrivacyIndicator: String] = [:]
    /// Recent banners, newest first (for the Alerts tool).
    @Published private(set) var bannerHistory: [(date: Date, title: String, subtitle: String?)] = []

    private var hudWork: DispatchWorkItem?
    private var bannerQueue: [BannerActivity] = []

    /// Shows (or updates in place) the level HUD; it hides after `seconds` without updates.
    func show(hud item: HUDActivity, for seconds: TimeInterval = 1.6) {
        DispatchQueue.main.async {
            var item = item
            if let current = self.hud { item.id = current.id } // update in place, no re-animate
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { self.hud = item }
            self.hudWork?.cancel()
            let w = DispatchWorkItem { withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) { self.hud = nil } }
            self.hudWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
        }
    }

    /// Queues a banner; banners show one at a time.
    func show(banner item: BannerActivity) {
        DispatchQueue.main.async {
            self.bannerHistory.insert((Date(), item.title, item.subtitle), at: 0)
            if self.bannerHistory.count > 50 { self.bannerHistory.removeLast() }
            if self.banner == nil { self.present(item) } else { self.bannerQueue.append(item) }
        }
    }

    func dismissBanner() {
        DispatchQueue.main.async {
            withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { self.banner = nil }
            if !self.bannerQueue.isEmpty {
                let next = self.bannerQueue.removeFirst()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { self.present(next) }
            }
        }
    }

    private func present(_ item: BannerActivity) {
        withAnimation(.spring(response: 0.45, dampingFraction: 0.78)) { banner = item }
        DispatchQueue.main.asyncAfter(deadline: .now() + item.duration) { [weak self] in
            if self?.banner?.id == item.id { self?.dismissBanner() }
        }
    }

    /// Shows a transient message on the closed notch (e.g. "+$49.00") for a few seconds.
    func show(flash item: FlashActivity, for seconds: TimeInterval = 5) {
        DispatchQueue.main.async {
            withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { self.flash = item }
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
                if self.flash?.id == item.id {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { self.flash = nil }
                }
            }
        }
    }
}

// MARK: - Panel commands

/// Lets tools drive the panel (e.g. Teleprompter closes it, Shelf opens to itself on drag).
final class PanelCommands {
    static let shared = PanelCommands()
    var open: (ToolID?) -> Void = { _ in }
    var close: () -> Void = {}
    /// Temporarily keeps the panel open while true (e.g. while a sheet or picker is up).
    var setHold: (Bool) -> Void = { _ in }
}

// MARK: - Memory relief

/// Hands memory that was freed after heavy work (closing the panel, log scans, image work)
/// back to macOS. The allocator otherwise keeps those pages reserved, inflating the footprint.
enum MemoryRelief {
    private static let queue = DispatchQueue(label: "crest.memory-relief", qos: .background)
    private static var pending = false   // queue-confined

    /// Coalesced: many calls within the delay produce one relief pass.
    static func soon(after delay: TimeInterval = 2) {
        queue.async {
            guard !pending else { return }
            pending = true
            queue.asyncAfter(deadline: .now() + delay) {
                pending = false
                _ = malloc_zone_pressure_relief(nil, 0)
            }
        }
    }
}
