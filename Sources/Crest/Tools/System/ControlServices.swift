import Foundation
import AppKit
import CoreGraphics
import CoreLocation
import IOKit.pwr_mgt

// MARK: - Night Light (gamma tint)

/// Warms every display by scaling its gamma ramp. macOS resets gamma on wake and
/// display changes, so it is re-applied then; ColorSync settings are restored when it
/// turns off and when Crest quits.
final class NightLight: ObservableObject {
    static let shared = NightLight()

    enum Schedule: String, Codable, CaseIterable {
        case off, sunset, custom
        var title: String {
            switch self {
            case .off: "Manual"
            case .sunset: "Sunset to sunrise"
            case .custom: "Custom"
            }
        }
    }

    struct Prefs: Codable, Equatable {
        var enabled = false
        var kelvin: Double = 3400
        var strength: Double = 0.85
        var schedule: Schedule = .off
        var fromMinutes = 22 * 60
        var toMinutes = 7 * 60
        var lastScheduleState: Bool?
    }

    @Published var prefs: Prefs {
        didSet {
            guard prefs != oldValue else { return }
            Store.save(prefs, to: "night-light")
            if prefs.enabled != oldValue.enabled || prefs.kelvin != oldValue.kelvin || prefs.strength != oldValue.strength {
                apply()
            }
            if prefs.schedule != oldValue.schedule || prefs.fromMinutes != oldValue.fromMinutes || prefs.toMinutes != oldValue.toMinutes {
                prefs.lastScheduleState = nil
                checkSchedule()
            }
        }
    }

    private typealias Ramp = (r: [CGGammaValue], g: [CGGammaValue], b: [CGGammaValue])
    private var originals: [CGDirectDisplayID: Ramp] = [:]
    private var tinted = false
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []

    private init() {
        prefs = Store.load(Prefs.self, from: "night-light") ?? Prefs()
    }

    func bootstrap() {
        let nc = NotificationCenter.default
        let ws = NSWorkspace.shared.notificationCenter
        observers.append(nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.reapplySoon()
        })
        observers.append(ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.checkSchedule()
            self?.reapplySoon()
        })
        observers.append(ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.reapplySoon()
        })
        observers.append(nc.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            self?.restore()
        })
        let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in self?.checkSchedule() }
        t.tolerance = 5
        RunLoop.main.add(t, forMode: .common)
        timer = t
        checkSchedule()
        if prefs.enabled { apply(fresh: true) }
    }

    // MARK: Gamma

    private func reapplySoon() {
        guard prefs.enabled else { return }
        // Give the window server a moment to finish resetting the displays.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.apply(fresh: true) }
    }

    func apply(fresh: Bool = false) {
        guard prefs.enabled else { restore(); return }
        if fresh && tinted {
            CGDisplayRestoreColorSyncSettings()
            originals.removeAll()
        }
        let mult = Self.multipliers(kelvin: prefs.kelvin, strength: prefs.strength)
        for display in Self.activeDisplays() {
            let size = CGDisplayGammaTableCapacity(display)
            guard size > 0 else { continue }
            if originals[display] == nil {
                var r = [CGGammaValue](repeating: 0, count: Int(size))
                var g = r, b = r
                var count: UInt32 = 0
                if CGGetDisplayTransferByTable(display, size, &r, &g, &b, &count) == .success, count > 0 {
                    originals[display] = (Array(r.prefix(Int(count))), Array(g.prefix(Int(count))), Array(b.prefix(Int(count))))
                } else {
                    // Fall back to a linear ramp.
                    let lin = (0..<256).map { CGGammaValue($0) / 255 }
                    originals[display] = (lin, lin, lin)
                }
            }
            guard let o = originals[display] else { continue }
            let r = o.r.map { $0 * mult.r }
            let g = o.g.map { $0 * mult.g }
            let b = o.b.map { $0 * mult.b }
            CGSetDisplayTransferByTable(display, UInt32(r.count), r, g, b)
        }
        tinted = true
    }

    func restore() {
        guard tinted else { return }
        CGDisplayRestoreColorSyncSettings()
        originals.removeAll()
        tinted = false
    }

    private static func activeDisplays() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)
        return Array(ids.prefix(Int(count)))
    }

    /// Colour-temperature to RGB (Tanner Helland's fit), blended toward white by strength.
    static func multipliers(kelvin: Double, strength: Double) -> (r: CGGammaValue, g: CGGammaValue, b: CGGammaValue) {
        let t = kelvin / 100
        var r: Double, g: Double, b: Double
        if t <= 66 {
            r = 255
            g = 99.4708025861 * log(t) - 161.1195681661
        } else {
            r = 329.698727446 * pow(t - 60, -0.1332047592)
            g = 288.1221695283 * pow(t - 60, -0.0755148492)
        }
        if t >= 66 { b = 255 } else if t <= 19 { b = 0 } else { b = 138.5177312231 * log(t - 10) - 305.0447927307 }
        func c(_ v: Double) -> Double { min(255, max(0, v)) / 255 }
        let s = min(1, max(0, strength))
        func mix(_ v: Double) -> CGGammaValue { CGGammaValue(1 - s * (1 - c(v))) }
        return (mix(r), mix(g), max(0.05, mix(b)))
    }

    // MARK: Schedule

    /// Turns on/off at schedule transitions only, so a manual toggle holds until the next one.
    func checkSchedule() {
        guard prefs.schedule != .off else { return }
        let should = scheduleWantsOn()
        if prefs.lastScheduleState != should {
            var p = prefs
            p.lastScheduleState = should
            p.enabled = should
            prefs = p
        }
    }

    func scheduleWantsOn(at date: Date = Date()) -> Bool {
        guard let (from, to) = window(for: date) else { return false }
        let cal = Calendar.current
        let now = cal.component(.hour, from: date) * 60 + cal.component(.minute, from: date)
        return from <= to ? (now >= from && now < to) : (now >= from || now < to)
    }

    /// Today's on/off minutes-from-midnight.
    func window(for date: Date = Date()) -> (Int, Int)? {
        switch prefs.schedule {
        case .off: return nil
        case .custom: return (prefs.fromMinutes, prefs.toMinutes)
        case .sunset:
            guard let sun = Self.sunTimes(on: date) else { return (19 * 60, 7 * 60) }
            let cal = Calendar.current
            let set = cal.component(.hour, from: sun.sunset) * 60 + cal.component(.minute, from: sun.sunset)
            let rise = cal.component(.hour, from: sun.sunrise) * 60 + cal.component(.minute, from: sun.sunrise)
            return (set, rise)
        }
    }

    /// Human readable status for the tile ("On until 07:02", "Turns on at 16:41").
    var statusText: String {
        guard let (from, to) = window() else { return prefs.enabled ? "On" : "Off" }
        func fmt(_ m: Int) -> String { String(format: "%02d:%02d", (m / 60) % 24, m % 60) }
        return prefs.enabled ? "On until \(fmt(to))" : "Turns on at \(fmt(from))"
    }

    /// NOAA sunrise/sunset approximation. Uses the last known location when Location
    /// Services already allows it, otherwise the time zone's longitude and a mid latitude.
    private static var sunCache: (key: String, value: (sunrise: Date, sunset: Date)?)?

    static func sunTimes(on date: Date) -> (sunrise: Date, sunset: Date)? {
        let key = TimerService.dayKey(date)
        if let c = sunCache, c.key == key { return c.value }
        let value = computeSunTimes(on: date)
        sunCache = (key, value)
        return value
    }

    private static func computeSunTimes(on date: Date) -> (sunrise: Date, sunset: Date)? {
        var lat = 40.0
        let tz = TimeZone.current
        var lon = Double(tz.secondsFromGMT(for: date) - Int(tz.daylightSavingTimeOffset(for: date))) / 3600 * 15
        let mgr = CLLocationManager()
        let status = mgr.authorizationStatus
        if status == .authorizedAlways || status == .authorized, let loc = mgr.location {
            lat = loc.coordinate.latitude
            lon = loc.coordinate.longitude
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let n = Double(cal.ordinality(of: .day, in: .year, for: date) ?? 1)
        let g = 2 * Double.pi / 365 * (n - 1)
        let eq = 229.18 * (0.000075 + 0.001868 * cos(g) - 0.032077 * sin(g) - 0.014615 * cos(2 * g) - 0.040849 * sin(2 * g))
        let decl = 0.006918 - 0.399912 * cos(g) + 0.070257 * sin(g) - 0.006758 * cos(2 * g)
            + 0.000907 * sin(2 * g) - 0.002697 * cos(3 * g) + 0.00148 * sin(3 * g)
        let latR = lat * .pi / 180
        let cosHA = cos(90.833 * .pi / 180) / (cos(latR) * cos(decl)) - tan(latR) * tan(decl)
        guard cosHA > -1, cosHA < 1 else { return nil } // polar day/night
        let ha = acos(cosHA) * 180 / .pi
        let riseUTC = 720 - 4 * (lon + ha) - eq
        let setUTC = 720 - 4 * (lon - ha) - eq
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let comps = cal.dateComponents([.year, .month, .day], from: date)
        guard let midnightUTC = utc.date(from: comps) else { return nil }
        return (midnightUTC.addingTimeInterval(riseUTC * 60), midnightUTC.addingTimeInterval(setUTC * 60))
    }
}

// MARK: - Built-in display brightness (private DisplayServices)

enum DisplayBrightness {
    private typealias GetFn = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetFn = @convention(c) (UInt32, Float) -> Int32

    private static let handle: UnsafeMutableRawPointer? =
        dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)

    private static let getFn: GetFn? = {
        guard let handle, let sym = dlsym(handle, "DisplayServicesGetBrightness") else { return nil }
        return unsafeBitCast(sym, to: GetFn.self)
    }()

    private static let setFn: SetFn? = {
        guard let handle, let sym = dlsym(handle, "DisplayServicesSetBrightness") else { return nil }
        return unsafeBitCast(sym, to: SetFn.self)
    }()

    static var builtInDisplay: CGDirectDisplayID? {
        NSScreen.screens.map(\.displayID).first { CGDisplayIsBuiltin($0) != 0 }
    }

    static func get() -> Double? {
        guard let getFn, let id = builtInDisplay else { return nil }
        var value: Float = 0
        guard getFn(id, &value) == 0 else { return nil }
        return Double(value)
    }

    @discardableResult
    static func set(_ value: Double) -> Bool {
        guard let setFn, let id = builtInDisplay else { return false }
        return setFn(id, Float(min(1, max(0, value)))) == 0
    }
}

// MARK: - Keyboard backlight (private CoreBrightness)

final class KeyboardBacklight {
    static let shared = KeyboardBacklight()

    private typealias GetFn = @convention(c) (AnyObject, Selector, UInt64) -> Float
    private typealias SetFn = @convention(c) (AnyObject, Selector, Float, UInt64) -> Bool
    private typealias BoolGetFn = @convention(c) (AnyObject, Selector, UInt64) -> Bool
    private typealias BoolSetFn = @convention(c) (AnyObject, Selector, Bool, UInt64) -> Bool
    private typealias IDsFn = @convention(c) (AnyObject, Selector) -> Unmanaged<NSArray>?

    private var client: NSObject?
    private var keyboardID: UInt64 = 1
    private let getSel = NSSelectorFromString("brightnessForKeyboard:")
    private let setSel = NSSelectorFromString("setBrightness:forKeyboard:")
    private let autoGetSel = NSSelectorFromString("isAutoBrightnessEnabledForKeyboard:")
    private let autoSetSel = NSSelectorFromString("enableAutoBrightness:forKeyboard:")

    private init() {
        _ = Bundle(path: "/System/Library/PrivateFrameworks/CoreBrightness.framework")?.load()
        guard let cls = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type else { return }
        let c = cls.init()
        guard c.responds(to: getSel), c.responds(to: setSel) else { return }
        let idsSel = NSSelectorFromString("copyKeyboardBacklightIDs")
        if c.responds(to: idsSel), let imp = c.method(for: idsSel) {
            let fn = unsafeBitCast(imp, to: IDsFn.self)
            // Deliberately not balancing the +1: a one-time tiny leak beats an over-release.
            guard let ids = fn(c, idsSel)?.takeUnretainedValue() as? [NSNumber], let first = ids.first else { return }
            keyboardID = first.uint64Value
        }
        client = c
    }

    var isSupported: Bool { client != nil }

    func brightness() -> Double? {
        guard let c = client, let imp = c.method(for: getSel) else { return nil }
        let v = unsafeBitCast(imp, to: GetFn.self)(c, getSel, keyboardID)
        return v.isFinite ? Double(v) : nil
    }

    func setBrightness(_ value: Double) {
        guard let c = client, let imp = c.method(for: setSel) else { return }
        _ = unsafeBitCast(imp, to: SetFn.self)(c, setSel, Float(min(1, max(0, value))), keyboardID)
    }

    var supportsAuto: Bool { client?.responds(to: autoGetSel) == true && client?.responds(to: autoSetSel) == true }

    func isAuto() -> Bool {
        guard let c = client, supportsAuto, let imp = c.method(for: autoGetSel) else { return false }
        return unsafeBitCast(imp, to: BoolGetFn.self)(c, autoGetSel, keyboardID)
    }

    func setAuto(_ on: Bool) {
        guard let c = client, supportsAuto, let imp = c.method(for: autoSetSel) else { return }
        _ = unsafeBitCast(imp, to: BoolSetFn.self)(c, autoSetSel, on, keyboardID)
    }
}

// MARK: - Keep awake

final class KeepAwake: ObservableObject {
    static let shared = KeepAwake()

    @Published private(set) var active = false
    /// nil while active means indefinitely.
    @Published private(set) var until: Date?
    @Published private(set) var chosenMinutes: Int?

    private var assertion: IOPMAssertionID = 0
    private var timer: Timer?

    func start(minutes: Int?) {
        stop()
        let ok = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                             IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                             "Crest Keep Awake" as CFString, &assertion)
        guard ok == kIOReturnSuccess else { return }
        active = true
        chosenMinutes = minutes
        if let minutes {
            let end = Date().addingTimeInterval(TimeInterval(minutes * 60))
            until = end
            let t = Timer(fire: end, interval: 0, repeats: false) { [weak self] _ in self?.stop() }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        } else {
            until = nil
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if assertion != 0 {
            IOPMAssertionRelease(assertion)
            assertion = 0
        }
        active = false
        until = nil
        chosenMinutes = nil
    }
}

// MARK: - System toggles (appearance, desktop icons, volume)

final class SystemToggles: ObservableObject {
    static let shared = SystemToggles()

    @Published private(set) var darkMode = false
    @Published private(set) var desktopIconsHidden = false
    @Published var volume: Double = 0.5
    @Published private(set) var muted = false
    @Published private(set) var volumeAvailable = true
    @Published var automationError: String?
    @Published private(set) var busy = false

    private let queue = DispatchQueue(label: "crest.controls", qos: .userInitiated)
    private let volumeDebouncer = Debouncer(delay: 0.08)
    private var themeObserver: NSObjectProtocol?

    private init() {
        darkMode = Self.readDarkMode()
        themeObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self?.darkMode = Self.readDarkMode() }
        }
    }

    func refresh() {
        darkMode = Self.readDarkMode()
        queue.async {
            let vol = Shell.run("/usr/bin/osascript", ["-e", "set s to get volume settings", "-e",
                                                       "return (output volume of s as text) & \",\" & (output muted of s as text)"]).output
            let parts = vol.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ",").map(String.init)
            let desk = Shell.run("/usr/bin/defaults", ["read", "com.apple.finder", "CreateDesktop"])
            let deskOut = desk.output.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            DispatchQueue.main.async {
                if parts.count == 2, let v = Double(parts[0]) {
                    self.volume = v / 100
                    self.muted = parts[1] == "true"
                    self.volumeAvailable = true
                } else {
                    self.volumeAvailable = false // e.g. an HDMI output with no software volume
                }
                self.desktopIconsHidden = desk.status == 0 && (deskOut == "0" || deskOut == "false" || deskOut == "no")
            }
        }
    }

    private static func readDarkMode() -> Bool {
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        let v = CFPreferencesCopyAppValue("AppleInterfaceStyle" as CFString, kCFPreferencesAnyApplication) as? String
        return v?.lowercased() == "dark"
    }

    func setDarkMode(_ on: Bool) {
        darkMode = on
        queue.async {
            let r = Shell.run("/usr/bin/osascript", ["-e",
                "tell application \"System Events\" to tell appearance preferences to set dark mode to \(on ? "true" : "false")"])
            DispatchQueue.main.async {
                if r.status != 0 {
                    self.darkMode = Self.readDarkMode()
                    self.automationError = "Allow Crest to control System Events in Privacy & Security › Automation."
                }
            }
        }
    }

    /// Writes Finder's CreateDesktop preference and relaunches Finder so it takes effect.
    func setDesktopIcons(hidden: Bool) {
        desktopIconsHidden = hidden
        busy = true
        queue.async {
            Shell.run("/usr/bin/defaults", ["write", "com.apple.finder", "CreateDesktop", "-bool", hidden ? "false" : "true"])
            Shell.run("/usr/bin/killall", ["Finder"])
            DispatchQueue.main.async { self.busy = false }
        }
    }

    func setVolume(_ v: Double) {
        volume = v
        if muted && v > 0 { muted = false }
        let level = Int((min(1, max(0, v)) * 100).rounded())
        volumeDebouncer.run { [queue] in
            queue.async { Shell.run("/usr/bin/osascript", ["-e", "set volume output volume \(level) without output muted"]) }
        }
    }

    func setMuted(_ on: Bool) {
        muted = on
        queue.async { Shell.run("/usr/bin/osascript", ["-e", "set volume output muted \(on ? "true" : "false")"]) }
    }

    func sleepDisplay() {
        queue.async { Shell.run("/usr/bin/pmset", ["displaysleepnow"]) }
    }

    func openFocusSettings() {
        let urls = ["x-apple.systempreferences:com.apple.Focus-Settings.extension",
                    "x-apple.systempreferences:com.apple.preference.notifications"]
        for s in urls { if let u = URL(string: s), NSWorkspace.shared.open(u) { return } }
    }
}
