import Foundation
import AppKit
import CoreAudio
import CoreMediaIO
import SwiftUI

// MARK: - CoreAudio process objects (macOS 14.4+)

/// Per-process audio state from CoreAudio's process object list.
enum AudioProcesses {
    struct Entry { var pid: pid_t; var bundleID: String?; var input: Bool; var output: Bool }

    static func fourCC(_ s: String) -> UInt32 { s.utf8.reduce(0) { ($0 << 8) | UInt32($1) } }

    private static let listSelector = fourCC("prs#")   // kAudioHardwarePropertyProcessObjectList
    private static let pidSelector = fourCC("ppid")    // kAudioProcessPropertyPID
    private static let bundleSelector = fourCC("pbid") // kAudioProcessPropertyBundleID
    private static let inputSelector = fourCC("piri")  // kAudioProcessPropertyIsRunningInput
    private static let outputSelector = fourCC("piro") // kAudioProcessPropertyIsRunningOutput

    private static func address(_ sel: UInt32) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    static var isSupported: Bool {
        var a = address(listSelector)
        return AudioObjectHasProperty(AudioObjectID(kAudioObjectSystemObject), &a)
    }

    static func list() -> [Entry]? {
        guard isSupported else { return nil }
        var a = address(listSelector)
        var size: UInt32 = 0
        let sys = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(sys, &a, 0, nil, &size) == noErr else { return nil }
        guard size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(sys, &a, 0, nil, &size, &ids) == noErr else { return nil }
        return ids.map { obj in
            Entry(pid: readUInt(obj, pidSelector).map { pid_t(bitPattern: $0) } ?? -1,
                  bundleID: readString(obj, bundleSelector),
                  input: (readUInt(obj, inputSelector) ?? 0) != 0,
                  output: (readUInt(obj, outputSelector) ?? 0) != 0)
        }
    }

    private static func readUInt(_ obj: AudioObjectID, _ sel: UInt32) -> UInt32? {
        var a = address(sel)
        guard AudioObjectHasProperty(obj, &a) else { return nil }
        var v: UInt32 = 0
        var s = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(obj, &a, 0, nil, &s, &v) == noErr ? v : nil
    }

    private static func readString(_ obj: AudioObjectID, _ sel: UInt32) -> String? {
        var a = address(sel)
        guard AudioObjectHasProperty(obj, &a) else { return nil }
        var v: Unmanaged<CFString>?
        var s = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(obj, &a, 0, nil, &s, &v) == noErr, let str = v?.takeRetainedValue() else { return nil }
        let r = str as String
        return r.isEmpty ? nil : r
    }

    /// Default input device is capturing for someone (no app attribution).
    static func defaultInputRunningSomewhere() -> Bool {
        guard let dev = SystemAudio.defaultDevice(input: true) else { return false }
        var a = address(kAudioDevicePropertyDeviceIsRunningSomewhere)
        var v: UInt32 = 0
        var s = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(dev, &a, 0, nil, &s, &v) == noErr && v != 0
    }
}

/// Resolves a pid / bundle ID to a user-facing app (helpers map to their parent app).
enum AppResolver {
    struct App: Equatable { var name: String; var bundleID: String? }

    static func resolve(pid: pid_t, bundleID: String?) -> App? {
        if let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular {
            return App(name: app.localizedName ?? app.bundleIdentifier ?? "App", bundleID: app.bundleIdentifier)
        }
        if let bid = bundleID {
            if bid.hasPrefix("com.apple.WebKit"), let safari = running("com.apple.Safari") { return safari }
            // com.google.Chrome.helper → com.google.Chrome, com.tinyspeck.slackmacgap.helper → …
            var parts = bid.split(separator: ".").map(String.init)
            while parts.count > 2 {
                if let app = running(parts.joined(separator: ".")) { return app }
                parts.removeLast()
            }
        }
        if let app = NSRunningApplication(processIdentifier: pid) {
            return App(name: app.localizedName ?? app.bundleIdentifier ?? "App", bundleID: app.bundleIdentifier)
        }
        var buf = [CChar](repeating: 0, count: 4096)
        if proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 {
            let path = String(cString: buf)
            // An executable inside an .app bundle → that app.
            if let range = path.range(of: ".app/") {
                let bundlePath = String(path[..<range.lowerBound]) + ".app"
                let b = Bundle(path: bundlePath)
                let name = (b?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (b?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                    ?? URL(fileURLWithPath: bundlePath).deletingPathExtension().lastPathComponent
                return App(name: name, bundleID: b?.bundleIdentifier)
            }
            return App(name: URL(fileURLWithPath: path).lastPathComponent, bundleID: nil)
        }
        return nil
    }

    static func running(_ bundleID: String) -> App? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return nil }
        return App(name: app.localizedName ?? bundleID, bundleID: bundleID)
    }
}

// MARK: - Camera & microphone monitor

/// Publishes which app is using the camera and microphone to LiveActivityCenter.privacy,
/// keeps a short log and announces the start of each use.
final class PrivacyMonitor: ObservableObject {
    static let shared = PrivacyMonitor()

    struct Event: Codable, Identifiable, Equatable {
        var id = UUID()
        var date: Date
        var device: String   // "camera" | "microphone"
        var app: String
        var started: Bool
    }

    @Published private(set) var micApps: [AppResolver.App] = []
    @Published private(set) var micInUse = false
    @Published private(set) var cameraInUse = false
    @Published private(set) var cameraApp: String = ""
    @Published private(set) var log: [Event] = Store.load([Event].self, from: "privacy-log") ?? []

    var attributionSupported: Bool { AudioProcesses.isSupported }

    private var timer: Timer?
    private var started = false
    private var cameraDevices: [CMIOObjectID] = []
    private var lastAnnounced: [String: (app: String, date: Date)] = [:]
    private lazy var micBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.scheduleCheck() }
    private lazy var cameraBlock: CMIOObjectPropertyListenerBlock = { [weak self] _, _ in self?.scheduleCheck() }
    private var checkPending = false

    private static let excludedBundlePrefixes = [
        "com.apple.corespeech", "com.apple.siri", "com.apple.assistant", "com.apple.audio.",
        "com.apple.SpeechRecognitionCore", "com.apple.accessibility.heard", "com.apple.CoreSpeech",
        "com.apple.controlcenter", "com.apple.systemsound", "com.apple.coreaudiod",
    ]

    static let cameraApps = [
        "com.apple.FaceTime", "us.zoom.xos", "com.microsoft.teams2", "com.microsoft.teams", "com.cisco.webexmeetingsapp",
        "Cisco-Systems.Spark", "com.webex.meetingmanager", "com.apple.PhotoBooth", "com.tinyspeck.slackmacgap",
        "com.hnc.Discord", "com.obsproject.obs-studio", "com.loom.desktop", "com.skype.skype", "com.apple.QuickTimePlayerX",
        "com.getaround.Around", "com.whereby.app", "com.apple.iMovieApp", "com.apple.ScreenSharing", "com.ecamm.EcammLive",
        "com.descript.beachcube", "com.mmhmm.app", "com.cleanshot.mac", "net.whatsapp.WhatsApp", "ru.keepcoder.Telegram",
        "com.google.meet",
    ]
    static let browsers = [
        "com.apple.Safari", "com.google.Chrome", "company.thebrowser.Browser", "org.mozilla.firefox",
        "com.microsoft.edgemac", "com.brave.Browser", "com.operasoftware.Opera", "com.vivaldi.Vivaldi",
    ]

    func start() {
        guard !started else { return }
        started = true
        // Microphone: default input "running somewhere" changes, plus process list changes.
        var sysAddr = AudioObjectPropertyAddress(mSelector: AudioProcesses.fourCC("prs#"), mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        if AudioProcesses.isSupported {
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &sysAddr, .main, micBlock)
        }
        if let dev = SystemAudio.defaultDevice(input: true) {
            var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                               mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectAddPropertyListenerBlock(dev, &a, .main, micBlock)
        }
        attachCameraListeners()
        // Safety net: per-process "running input" flips don't always notify.
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.check() }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        timer = t
        check(initial: true)
    }

    private func scheduleCheck() {
        guard !checkPending else { return }
        checkPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            self.checkPending = false
            self.check()
        }
    }

    // MARK: Camera (CoreMediaIO)

    private func attachCameraListeners() {
        var a = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
                                          mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                          mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        CMIOObjectAddPropertyListenerBlock(CMIOObjectID(kCMIOObjectSystemObject), &a, .main) { [weak self] _, _ in
            self?.refreshCameraDevices()
            self?.scheduleCheck()
        }
        refreshCameraDevices()
    }

    private func refreshCameraDevices() {
        let devices = Self.cameraDeviceIDs()
        for dev in devices where !cameraDevices.contains(dev) {
            var a = Self.runningAddress
            CMIOObjectAddPropertyListenerBlock(dev, &a, .main, cameraBlock)
        }
        cameraDevices = devices
    }

    private static var runningAddress: CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
                                  mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeWildcard),
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementWildcard))
    }

    private static func cameraDeviceIDs() -> [CMIOObjectID] {
        var a = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
                                          mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                          mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var size: UInt32 = 0
        let sys = CMIOObjectID(kCMIOObjectSystemObject)
        guard CMIOObjectGetPropertyDataSize(sys, &a, 0, nil, &size) == 0, size > 0 else { return [] }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(sys, &a, 0, nil, size, &used, &ids) == 0 else { return [] }
        return Array(ids.prefix(Int(used) / MemoryLayout<CMIOObjectID>.size))
    }

    private func cameraRunning() -> Bool {
        cameraDevices.contains { dev in
            var a = Self.runningAddress
            var v: UInt32 = 0
            var used: UInt32 = 0
            return CMIOObjectGetPropertyData(dev, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &v) == 0 && v != 0
        }
    }

    /// The camera user isn't exposed publicly: pick the most likely running app.
    private func guessCameraApp(micApps: [AppResolver.App]) -> String {
        let known = Set(Self.cameraApps)
        if let m = micApps.first(where: { known.contains($0.bundleID ?? "") || Self.browsers.contains($0.bundleID ?? "") }) {
            return m.name
        }
        let front = NSWorkspace.shared.frontmostApplication
        if let f = front, let bid = f.bundleIdentifier, known.contains(bid) || Self.browsers.contains(bid) {
            return f.localizedName ?? ""
        }
        let running = NSWorkspace.shared.runningApplications
        for bid in Self.cameraApps {
            if let app = running.first(where: { $0.bundleIdentifier == bid }) { return app.localizedName ?? "" }
        }
        return ""
    }

    // MARK: Check

    private func check(initial: Bool = false) {
        // Microphone
        var apps: [AppResolver.App] = []
        var micOn: Bool
        if let list = AudioProcesses.list() {
            let me = getpid()
            for e in list where e.input && e.pid != me {
                if let bid = e.bundleID, Self.excludedBundlePrefixes.contains(where: { bid.hasPrefix($0) }) { continue }
                if let app = AppResolver.resolve(pid: e.pid, bundleID: e.bundleID),
                   app.bundleID != Bundle.main.bundleIdentifier, !apps.contains(app) {
                    apps.append(app)
                }
            }
            micOn = !apps.isEmpty
        } else {
            micOn = AudioProcesses.defaultInputRunningSomewhere()
        }

        // Camera — Crest's own Mirror shouldn't count.
        var camOn = cameraRunning()
        if camOn && CameraController.shared.running { camOn = false }
        let camApp = camOn ? guessCameraApp(micApps: apps) : ""

        let micName = apps.map(\.name).joined(separator: ", ")
        let wasMic = micInUse, wasCam = cameraInUse
        let oldMicName = micApps.map(\.name).joined(separator: ", ")
        if apps != micApps { micApps = apps }
        if micOn != micInUse { micInUse = micOn }
        if camOn != cameraInUse { cameraInUse = camOn }
        if camApp != cameraApp { cameraApp = camApp }

        var privacy: [LiveActivityCenter.PrivacyIndicator: String] = [:]
        if micOn { privacy[.microphone] = micName }
        if camOn { privacy[.camera] = camApp }
        if LiveActivityCenter.shared.privacy != privacy { LiveActivityCenter.shared.privacy = privacy }

        guard !initial else {
            // Log a use already under way at launch, unless the log already shows it open.
            func isOpen(_ device: String) -> Bool { log.first { $0.device == device }?.started == true }
            if micOn && !isOpen("microphone") { record("microphone", micName, started: true) }
            if !micOn && isOpen("microphone") { record("microphone", log.first { $0.device == "microphone" }?.app ?? "", started: false) }
            if camOn && !isOpen("camera") { record("camera", camApp, started: true) }
            if !camOn && isOpen("camera") { record("camera", log.first { $0.device == "camera" }?.app ?? "", started: false) }
            if camOn { cameraLogName = camApp }
            return
        }
        if micOn != wasMic || (micOn && micName != oldMicName && !micName.isEmpty) {
            record("microphone", micOn ? micName : oldMicName, started: micOn)
            if micOn { announce("microphone", app: micName) }
        }
        if camOn != wasCam {
            record("camera", camOn ? camApp : cameraLogName, started: camOn)
            if camOn { announce("camera", app: camApp) }
        }
        if camOn { cameraLogName = camApp }
    }

    private var cameraLogName = ""

    private func record(_ device: String, _ app: String, started: Bool) {
        log.insert(Event(date: Date(), device: device, app: app, started: started), at: 0)
        if log.count > 20 { log.removeLast(log.count - 20) }
        Store.save(log, to: "privacy-log")
    }

    func clearLog() {
        log = []
        Store.save(log, to: "privacy-log")
    }

    private func announce(_ device: String, app: String) {
        guard AmbientSettings.shared.privacyBanners else { return }
        // Don't repeat for the same app within a few minutes (calls toggle the mic often).
        if let last = lastAnnounced[device], last.app == app, Date().timeIntervalSince(last.date) < 300 { return }
        lastAnnounced[device] = (app, Date())
        let isCam = device == "camera"
        LiveActivityCenter.shared.show(banner: .init(
            icon: .symbol(isCam ? "video.fill" : "mic.fill", isCam ? Palette.green : Palette.orange),
            title: isCam ? "Camera in use" : "Microphone in use",
            subtitle: app.isEmpty ? nil : app,
            tint: isCam ? Palette.green : Palette.orange, duration: 3))
    }
}
