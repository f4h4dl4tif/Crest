import Foundation
import IOKit
import IOKit.ps
import SwiftUI

/// Mac battery state from IOPowerSources, with banners when the charger is plugged in or
/// removed and when the battery runs low.
final class PowerMonitor: ObservableObject {
    static let shared = PowerMonitor()

    struct State: Equatable {
        var hasBattery = false
        var level: Double = 0              // 0...1
        var onAC = false
        var charging = false
        var charged = false
        var minutesToEmpty: Int?           // nil while calculating
        var minutesToFull: Int?
        var condition: String?             // "Normal", "Service Recommended"…
        var healthPercent: Int?            // max capacity vs design
        var cycleCount: Int?
        var temperature: Double?           // °C
    }

    @Published private(set) var state = State()

    private var source: CFRunLoopSource?
    private var started = false
    private var warnedThresholds: Set<Int> = []
    private var lastOnAC: Bool?
    private var lastBannerAt = Date.distantPast

    func start() {
        guard !started else { return }
        started = true
        let callback: IOPowerSourceCallbackType = { _ in
            DispatchQueue.main.async { PowerMonitor.shared.refresh(fromNotification: true) }
        }
        if let src = IOPSNotificationCreateRunLoopSource(callback, nil)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
            source = src
        }
        refresh(fromNotification: false)
    }

    func refresh(fromNotification: Bool = false) {
        var s = Self.read()
        let reg = Self.registryDetails()
        s.healthPercent = reg.health
        s.cycleCount = reg.cycles
        s.temperature = reg.temperature
        let previous = lastOnAC
        lastOnAC = s.onAC
        if s != state { state = s }
        guard fromNotification, s.hasBattery else { return }

        if let previous, previous != s.onAC {
            powerSourceChanged(s)
        }
        // Low battery, once per discharge.
        if s.onAC {
            warnedThresholds.removeAll()
        } else if AmbientSettings.shared.lowBatteryWarnings {
            let pct = Int((s.level * 100).rounded())
            for threshold in [10, 20] where pct <= threshold && !warnedThresholds.contains(threshold) {
                warnedThresholds.formUnion([10, 20].filter { $0 >= threshold })
                LiveActivityCenter.shared.show(banner: .init(
                    icon: .symbol(threshold <= 10 ? "battery.0percent" : "battery.25percent", Palette.red),
                    title: threshold <= 10 ? "Battery critically low" : "Low battery",
                    subtitle: s.minutesToEmpty.map { "About \(Fmt.duration(TimeInterval($0 * 60))) left · plug in soon" } ?? "Plug in soon",
                    trailing: "\(pct)%", progress: s.level, tint: Palette.red, duration: 6))
                break
            }
        }
    }

    private func powerSourceChanged(_ s: State) {
        guard AmbientSettings.shared.chargingAnimation else { return }
        // Loose connectors can bounce; don't stack banners.
        guard Date().timeIntervalSince(lastBannerAt) > 1.5 else { return }
        lastBannerAt = Date()
        let pct = "\(Int((s.level * 100).rounded()))%"
        if s.onAC {
            let title = s.charging ? "Charging" : (s.charged || s.level >= 0.995 ? "Fully charged" : "Connected to power")
            let subtitle: String? = s.charging
                ? (s.minutesToFull.map { "Full in \(Fmt.duration(TimeInterval($0 * 60)))" } ?? "Power adapter connected")
                : (s.charged || s.level >= 0.995 ? "Power adapter connected" : "Charging on hold")
            LiveActivityCenter.shared.show(banner: .init(
                icon: .symbol("bolt.fill", Palette.green), title: title, subtitle: subtitle,
                trailing: pct, progress: s.level, tint: Palette.green, duration: 3))
        } else {
            let left = s.minutesToEmpty.map { " · \(Fmt.duration(TimeInterval($0 * 60))) left" } ?? ""
            LiveActivityCenter.shared.show(banner: .init(
                icon: .symbol(Self.batterySymbol(s.level), s.level <= 0.2 ? Palette.red : Palette.text),
                title: "On battery\(left)", subtitle: nil,
                trailing: pct, progress: s.level, tint: s.level <= 0.2 ? Palette.red : Palette.green, duration: 2.5))
        }
    }

    static func batterySymbol(_ level: Double, charging: Bool = false) -> String {
        if charging { return "battery.100percent.bolt" }
        switch level {
        case ..<0.13: return "battery.0percent"
        case ..<0.38: return "battery.25percent"
        case ..<0.63: return "battery.50percent"
        case ..<0.88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    // MARK: Reading

    private static func read() -> State {
        var s = State()
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return s }
        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  (desc[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            s.hasBattery = true
            let cur = desc[kIOPSCurrentCapacityKey] as? Int ?? 0
            let max = desc[kIOPSMaxCapacityKey] as? Int ?? 100
            s.level = max > 0 ? Double(cur) / Double(max) : 0
            s.onAC = (desc[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            s.charging = desc[kIOPSIsChargingKey] as? Bool ?? false
            s.charged = desc[kIOPSIsChargedKey] as? Bool ?? false
            if let t = desc[kIOPSTimeToEmptyKey] as? Int, t > 0, !s.onAC { s.minutesToEmpty = t }
            if let t = desc[kIOPSTimeToFullChargeKey] as? Int, t > 0, s.charging { s.minutesToFull = t }
            s.condition = desc[kIOPSBatteryHealthConditionKey] as? String ?? desc[kIOPSBatteryHealthKey] as? String
            break
        }
        if !s.hasBattery {
            s.onAC = true
        }
        return s
    }

    /// Health, cycle count and temperature from AppleSmartBattery in the IORegistry.
    private static func registryDetails() -> (health: Int?, cycles: Int?, temperature: Double?) {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return (nil, nil, nil) }
        defer { IOObjectRelease(service) }
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dict = props?.takeRetainedValue() as? [String: Any] else { return (nil, nil, nil) }
        let data = dict["BatteryData"] as? [String: Any] ?? [:]
        func int(_ k: String) -> Int? { (dict[k] as? Int) ?? (data[k] as? Int) }
        var health: Int?
        if let design = int("DesignCapacity"), design > 0,
           let full = int("AppleRawMaxCapacity") ?? int("NominalChargeCapacity") {
            health = min(100, Int((Double(full) / Double(design) * 100).rounded()))
        }
        let temp = int("Temperature").map { Double($0) / 100 }
        return (health, int("CycleCount"), temp)
    }
}
