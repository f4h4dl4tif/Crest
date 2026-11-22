import Foundation
import AppKit
import CoreGraphics
import SwiftUI

/// Best-effort incoming-call detection. macOS has no public API for incoming FaceTime or
/// iPhone calls, so while FaceTime (or Phone) is running this polls the on-screen window
/// list once a second for the call notification and checks whether a ringtone is playing.
final class CallDetector: ObservableObject {
    static let shared = CallDetector()

    @Published private(set) var watching = false

    private static let callApps = ["com.apple.FaceTime", "com.apple.mobilephone"]
    private static let ringtoneProcesses = ["com.apple.FaceTime", "com.apple.mobilephone", "com.apple.TelephonyUtilities",
                                            "com.apple.telephonyutilities.callservicesd", "callservicesd", "avconferenced"]
    private static let callWords = ["incoming", "call", "facetime", "anruf", "appel", "llamada", "chiamata", "chamada", "通話", "来电"]

    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var ringing = false
    private var quietSince: Date?

    func start() {
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      Self.callApps.contains(app.bundleIdentifier ?? "") else { return }
                self?.update()
            })
        }
        update()
    }

    func update() {
        let callAppRunning = NSWorkspace.shared.runningApplications.contains { Self.callApps.contains($0.bundleIdentifier ?? "") }
        let want = AmbientSettings.shared.calls && callAppRunning
        if want, timer == nil {
            let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.poll() }
            t.tolerance = 0.2
            RunLoop.main.add(t, forMode: .common)
            timer = t
        } else if !want {
            timer?.invalidate()
            timer = nil
            ringing = false
        }
        if watching != want { watching = want }
    }

    private func poll() {
        let detected = Self.detectIncomingCall()
        if detected {
            quietSince = nil
            if !ringing {
                ringing = true
                announce()
            }
        } else if ringing {
            // Require a few quiet seconds before a new call can be announced.
            if quietSince == nil { quietSince = Date() }
            if let q = quietSince, Date().timeIntervalSince(q) > 4 { ringing = false; quietSince = nil }
        }
    }

    private static func detectIncomingCall() -> Bool {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return false }
        var notificationVisible = false
        for w in windows {
            let owner = w[kCGWindowOwnerName as String] as? String ?? ""
            let name = (w[kCGWindowName as String] as? String ?? "").lowercased()
            let layer = w[kCGWindowLayer as String] as? Int ?? 0
            guard owner == "FaceTime" || owner == "Phone" || owner == "NotificationCenter" || owner == "Notification Center" else { continue }
            if owner != "FaceTime" && owner != "Phone" && layer > 0 { notificationVisible = true }
            // Window titles need Screen Recording permission; when present they're the strongest hint.
            if !name.isEmpty, callWords.contains(where: { name.contains($0) }), layer > 0 || owner != "NotificationCenter" {
                if owner == "NotificationCenter" || name.contains("incoming") { return true }
            }
        }
        // A notification is on screen while FaceTime/call services play a ringtone.
        return notificationVisible && ringtonePlaying()
    }

    private static func ringtonePlaying() -> Bool {
        guard let list = AudioProcesses.list() else { return false }
        return list.contains { e in
            guard e.output else { return false }
            if let bid = e.bundleID, ringtoneProcesses.contains(bid) { return true }
            if let app = NSRunningApplication(processIdentifier: e.pid), let bid = app.bundleIdentifier {
                return ringtoneProcesses.contains(bid)
            }
            return false
        }
    }

    private func announce() {
        LiveActivityCenter.shared.show(banner: .init(
            icon: .app("com.apple.FaceTime"), title: "Incoming call", subtitle: "FaceTime",
            tint: Palette.green, actionTitle: "Answer",
            action: {
                if let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.FaceTime").first {
                    app.activate()
                } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.FaceTime") {
                    NSWorkspace.shared.openApplication(at: url, configuration: .init())
                }
            },
            duration: 20))
    }
}
