import Foundation
import SwiftUI

/// Entry point for everything in the Ambient folder: media-key HUD, power and Bluetooth
/// banners, the camera/mic indicator and notch alerts. Called once at launch.
enum AmbientServices {
    private static var started = false

    static func start() {
        guard !started else { return }
        started = true
        VolumeMonitor.shared.start()
        MediaKeyTap.shared.start()
        PowerMonitor.shared.start()
        BluetoothMonitor.shared.start()
        PrivacyMonitor.shared.start()
        CalendarAlerts.shared.start()
        MessagesWatcher.shared.start()
        CallDetector.shared.start()
    }
}

/// User preferences for the ambient features, persisted in UserDefaults.
final class AmbientSettings: ObservableObject {
    static let shared = AmbientSettings()
    private let d = UserDefaults.standard

    /// Show the notch HUD when the output volume changes.
    @Published var volumeHUD: Bool { didSet { save(volumeHUD, "volumeHUD") } }
    /// Intercept the volume/brightness/keyboard-light keys and replace the system OSD.
    @Published var replaceSystemHUD: Bool { didSet { save(replaceSystemHUD, "replaceSystemHUD"); MediaKeyTap.shared.update() } }
    @Published var deviceBanners: Bool { didSet { save(deviceBanners, "deviceBanners") } }
    @Published var chargingAnimation: Bool { didSet { save(chargingAnimation, "chargingAnimation") } }
    @Published var lowBatteryWarnings: Bool { didSet { save(lowBatteryWarnings, "lowBatteryWarnings") } }
    @Published var privacyBanners: Bool { didSet { save(privacyBanners, "privacyBanners") } }
    @Published var calendarAlerts: Bool { didSet { save(calendarAlerts, "calendarAlerts"); CalendarAlerts.shared.update() } }
    @Published var calendarLeadMinutes: Int { didSet { d.set(calendarLeadMinutes, forKey: key("calendarLead")) } }
    @Published var messages: Bool { didSet { save(messages, "messages"); MessagesWatcher.shared.update() } }
    @Published var calls: Bool { didSet { save(calls, "calls"); CallDetector.shared.update() } }

    private init() {
        func b(_ k: String, _ def: Bool) -> Bool {
            UserDefaults.standard.object(forKey: "crest.ambient." + k) as? Bool ?? def
        }
        volumeHUD = b("volumeHUD", true)
        replaceSystemHUD = b("replaceSystemHUD", false)
        deviceBanners = b("deviceBanners", true)
        chargingAnimation = b("chargingAnimation", true)
        lowBatteryWarnings = b("lowBatteryWarnings", true)
        privacyBanners = b("privacyBanners", true)
        calendarAlerts = b("calendarAlerts", true)
        let lead = UserDefaults.standard.integer(forKey: "crest.ambient.calendarLead")
        calendarLeadMinutes = lead > 0 ? lead : 5
        messages = b("messages", false)
        calls = b("calls", false)
    }

    private func key(_ k: String) -> String { "crest.ambient." + k }
    private func save(_ v: Bool, _ k: String) { d.set(v, forKey: key(k)) }

    static let leadOptions = [1, 2, 5, 10, 15]
}
