import Foundation
import AppKit
import IOKit
import IOKit.hid
import IOBluetooth
import CoreAudio
import SwiftUI

/// A connected Bluetooth accessory and whatever battery levels it reports.
struct BTDevice: Identifiable, Equatable {
    var id: String { address ?? name }
    var name: String
    var address: String?
    var minorType: String?
    var main: Int?
    var left: Int?
    var right: Int?
    var caseLevel: Int?

    var symbol: String { BTDevice.symbol(name: name, minorType: minorType) }
    var hasBattery: Bool { main != nil || left != nil || right != nil || caseLevel != nil }
    /// The lowest bud/main level, for a single "82%" readout.
    var summaryLevel: Int? {
        let buds = [left, right].compactMap { $0 }
        if !buds.isEmpty { return buds.min() }
        return main ?? caseLevel
    }

    static func symbol(name: String, minorType: String?) -> String {
        let n = name.lowercased(), t = (minorType ?? "").lowercased()
        if n.contains("airpods max") { return "airpodsmax" }
        if n.contains("airpods pro") { return "airpodspro" }
        if n.contains("airpods") { return "airpods" }
        if n.contains("beats") { return "beats.headphones" }
        if n.contains("trackpad") { return "hand.point.up.left.fill" }
        if n.contains("magic mouse") { return "magicmouse.fill" }
        if t.contains("mouse") || n.contains("mouse") || n.contains("mx master") { return "computermouse.fill" }
        if t.contains("keyboard") || n.contains("keyboard") || n.contains("keys") { return "keyboard.fill" }
        if t.contains("gamepad") || t.contains("joystick") || n.contains("controller") { return "gamecontroller.fill" }
        if t.contains("speaker") || n.contains("speaker") || n.contains("homepod") { return "hifispeaker.fill" }
        if t.contains("headphone") || t.contains("headset") || n.contains("buds") || n.contains("headphone") { return "headphones" }
        if t.contains("phone") || n.contains("iphone") { return "iphone" }
        return "dot.radiowaves.left.and.right"
    }
}

/// Watches Bluetooth accessories connecting and reads their batteries from the IORegistry
/// (Apple HID devices) and `system_profiler` (AirPods and other audio devices).
final class BluetoothMonitor: NSObject, ObservableObject {
    static let shared = BluetoothMonitor()

    @Published private(set) var devices: [BTDevice] = []
    @Published private(set) var loading = false
    @Published private(set) var lastRefresh: Date?

    private let queue = DispatchQueue(label: "crest.bluetooth", qos: .utility)
    private var started = false
    private var startedAt = Date()
    private var connectNote: IOBluetoothUserNotification?
    private var recentBanners: [String: Date] = [:]
    private var visibleCount = 0
    private var visibleTimer: Timer?
    private var refreshing = false
    private var pendingRefresh = false

    // Fallback (no Bluetooth usage description): CoreAudio + IOKit HID notifications.
    private var notifyPort: IONotificationPortRef?
    private var knownAudioDevices: Set<AudioDeviceID> = []
    private lazy var audioDevicesBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.audioDevicesChanged() }

    /// IOBluetooth needs NSBluetoothAlwaysUsageDescription, or TCC terminates the app.
    static var canUseIOBluetooth: Bool {
        Bundle.main.object(forInfoDictionaryKey: "NSBluetoothAlwaysUsageDescription") != nil
    }

    func start() {
        guard !started else { return }
        started = true
        startedAt = Date()
        if Self.canUseIOBluetooth {
            connectNote = IOBluetoothDevice.register(forConnectNotifications: self, selector: #selector(didConnect(_:device:)))
        } else {
            startFallbackWatchers()
        }
        refresh()
    }

    // MARK: Visibility (Devices tab)

    func setVisible(_ visible: Bool) {
        visibleCount = max(0, visibleCount + (visible ? 1 : -1))
        if visibleCount > 0 {
            refresh()
            if visibleTimer == nil {
                let t = Timer(timeInterval: 120, repeats: true) { [weak self] _ in self?.refresh() }
                t.tolerance = 10
                RunLoop.main.add(t, forMode: .common)
                visibleTimer = t
            }
        } else {
            visibleTimer?.invalidate()
            visibleTimer = nil
        }
    }

    // MARK: Connect events

    @objc private func didConnect(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        device.register(forDisconnectNotification: self, selector: #selector(didDisconnect(_:device:)))
        // Registration replays already-connected devices; only announce real connections.
        guard Date().timeIntervalSince(startedAt) > 4 else { return }
        let name = device.name ?? device.nameOrAddress ?? "Bluetooth device"
        accessoryConnected(name: name, address: device.addressString)
    }

    @objc private func didDisconnect(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        note.unregister()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.refresh() }
    }

    /// Waits briefly so the accessory has reported its battery, then announces it.
    private func accessoryConnected(name: String, address: String?) {
        let key = name.lowercased()
        if let last = recentBanners[key], Date().timeIntervalSince(last) < 20 { return }
        recentBanners[key] = Date()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            self.refresh { devices in
                guard AmbientSettings.shared.deviceBanners else { return }
                let match = devices.first { d in
                    (address != nil && d.address?.lowercased().replacingOccurrences(of: "-", with: ":") ==
                        address?.lowercased().replacingOccurrences(of: "-", with: ":")) || d.name == name
                }
                let dev = match ?? BTDevice(name: name, address: address)
                Self.announce(dev)
            }
        }
    }

    private static func announce(_ dev: BTDevice) {
        var subtitle = "Connected"
        if dev.left != nil || dev.right != nil {
            var parts: [String] = []
            if let l = dev.left { parts.append("L \(l)%") }
            if let r = dev.right { parts.append("R \(r)%") }
            if let c = dev.caseLevel { parts.append("Case \(c)%") }
            subtitle = parts.joined(separator: " · ")
        }
        let level = dev.summaryLevel
        let tint: Color = (level ?? 100) <= 20 ? Palette.red : Palette.green
        LiveActivityCenter.shared.show(banner: .init(
            icon: .symbol(dev.symbol, Palette.text), title: dev.name, subtitle: subtitle,
            trailing: level.map { "\($0)%" }, progress: level.map { Double($0) / 100 },
            tint: tint, duration: 4))
    }

    // MARK: Refresh

    /// Re-reads batteries off the main thread; `completion` runs on main with the new list.
    func refresh(completion: (([BTDevice]) -> Void)? = nil) {
        if refreshing {
            pendingRefresh = true
            if let completion {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { completion(self.devices) }
            }
            return
        }
        refreshing = true
        loading = devices.isEmpty
        queue.async {
            let list = Self.readDevices()
            DispatchQueue.main.async {
                self.refreshing = false
                self.loading = false
                self.lastRefresh = Date()
                if list != self.devices { self.devices = list }
                completion?(list)
                if self.pendingRefresh {
                    self.pendingRefresh = false
                    self.refresh()
                }
            }
        }
    }

    private static func readDevices() -> [BTDevice] {
        var devices = profilerDevices()
        // HID batteries are live (system_profiler can lag): merge or add.
        for hid in hidBatteries() {
            if let i = devices.firstIndex(where: { $0.name == hid.name ||
                ($0.address != nil && $0.address?.lowercased() == hid.address?.lowercased()) }) {
                devices[i].main = hid.level
            } else if hid.bluetooth {
                devices.append(BTDevice(name: hid.name, address: hid.address, minorType: nil, main: hid.level))
            }
        }
        return devices.sorted { ($0.hasBattery ? 0 : 1, $0.name) < ($1.hasBattery ? 0 : 1, $1.name) }
    }

    /// Connected devices from `system_profiler SPBluetoothDataType -json`.
    private static func profilerDevices() -> [BTDevice] {
        let out = Shell.run("/usr/sbin/system_profiler", ["SPBluetoothDataType", "-json"]).output
        guard let data = out.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sections = root["SPBluetoothDataType"] as? [[String: Any]] else { return [] }
        var result: [BTDevice] = []
        for section in sections {
            guard let connected = section["device_connected"] as? [[String: Any]] else { continue }
            for entry in connected {
                for (name, value) in entry {
                    guard let f = value as? [String: Any] else { continue }
                    func pct(_ k: String) -> Int? {
                        guard let s = f[k] as? String else { return nil }
                        return Int(s.trimmingCharacters(in: CharacterSet(charactersIn: "% ")))
                    }
                    result.append(BTDevice(name: name, address: f["device_address"] as? String,
                                           minorType: f["device_minorType"] as? String,
                                           main: pct("device_batteryLevelMain") ?? pct("device_batteryLevel"),
                                           left: pct("device_batteryLevelLeft"), right: pct("device_batteryLevelRight"),
                                           caseLevel: pct("device_batteryLevelCase")))
                }
            }
        }
        return result
    }

    private struct HIDBattery { var name: String; var address: String?; var level: Int; var bluetooth: Bool }

    /// Apple keyboards, mice and trackpads publish BatteryPercent in the IORegistry.
    private static func hidBatteries() -> [HIDBattery] {
        var out: [HIDBattery] = []
        var seen = Set<String>()
        for cls in ["AppleDeviceManagementHIDEventService", "IOHIDDevice"] {
            var iter: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(cls), &iter) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(iter) }
            while case let entry = IOIteratorNext(iter), entry != 0 {
                defer { IOObjectRelease(entry) }
                func prop(_ k: String) -> Any? {
                    IORegistryEntryCreateCFProperty(entry, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
                }
                guard let level = prop("BatteryPercent") as? Int,
                      let name = prop("Product") as? String, !seen.contains(name) else { continue }
                seen.insert(name)
                let transport = (prop("Transport") as? String ?? "").lowercased()
                out.append(HIDBattery(name: name, address: prop("DeviceAddress") as? String, level: level,
                                      bluetooth: transport.contains("bluetooth")))
            }
        }
        return out
    }

    // MARK: Fallback watchers (no IOBluetooth)

    private func startFallbackWatchers() {
        // Bluetooth audio (AirPods, headphones, speakers) shows up as a CoreAudio device.
        knownAudioDevices = Set(Self.bluetoothAudioDevices().map(\.id))
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                           mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, .main, audioDevicesBlock)

        // Bluetooth keyboards, mice and trackpads appear as HID devices.
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        notifyPort = port
        CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port).takeUnretainedValue(), .defaultMode)
        let callback: IOServiceMatchingCallback = { _, iter in
            var names: [String] = []
            while case let entry = IOIteratorNext(iter), entry != 0 {
                defer { IOObjectRelease(entry) }
                func prop(_ k: String) -> Any? {
                    IORegistryEntryCreateCFProperty(entry, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
                }
                let transport = (prop("Transport") as? String ?? "").lowercased()
                if transport.contains("bluetooth"), let name = prop("Product") as? String { names.append(name) }
            }
            DispatchQueue.main.async {
                let m = BluetoothMonitor.shared
                guard Date().timeIntervalSince(m.startedAt) > 4 else { return }
                for n in Set(names) { m.accessoryConnected(name: n, address: nil) }
            }
        }
        var iter: io_iterator_t = 0
        if IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, IOServiceMatching("IOHIDDevice"),
                                            callback, nil, &iter) == KERN_SUCCESS {
            // Drain existing devices to arm the notification (silently: startedAt guard).
            callback(nil, iter)
        }
    }

    private func audioDevicesChanged() {
        let current = Self.bluetoothAudioDevices()
        let ids = Set(current.map(\.id))
        let added = current.filter { !knownAudioDevices.contains($0.id) }
        let removed = !knownAudioDevices.subtracting(ids).isEmpty
        knownAudioDevices = ids
        var names = Set<String>()
        for d in added where names.insert(d.name).inserted {
            accessoryConnected(name: d.name, address: nil)
        }
        if removed { refresh() }
    }

    private static func bluetoothAudioDevices() -> [(id: AudioDeviceID, name: String)] {
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                           mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var t = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
                                               mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var transport: UInt32 = 0
            var s = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(id, &t, 0, nil, &s, &transport) == noErr,
                  transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE else { return nil }
            var n = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                               mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var name: Unmanaged<CFString>?
            var ns = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(id, &n, 0, nil, &ns, &name) == noErr, let str = name?.takeRetainedValue() else { return nil }
            return (id, str as String)
        }
    }
}
