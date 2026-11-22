import SwiftUI
import Carbon
import ServiceManagement

enum OpenMode: String, CaseIterable, Codable { case hover, click }

enum PanelSize: String, CaseIterable, Codable {
    case small, regular, large
    var title: String { rawValue.capitalized }
    /// Width and content height (between the header strip and the tab bar).
    var dims: CGSize {
        switch self {
        case .small: CGSize(width: 610, height: 236)
        case .regular: CGSize(width: 690, height: 268)
        case .large: CGSize(width: 800, height: 320)
        }
    }
}

enum ClosedStyle: String, CaseIterable, Codable {
    case live, minimal
    var title: String { self == .live ? "Live activities" : "Plain notch" }
}

enum DisplayMode: String, CaseIterable, Codable {
    case notched, main, all
    var title: String {
        switch self {
        case .notched: "Built-in / notch display"
        case .main: "Main display"
        case .all: "Every display"
        }
    }
}

struct HotKeySpec: Codable, Equatable {
    var keyCode: UInt32
    var carbonModifiers: UInt32
    static let `default` = HotKeySpec(keyCode: UInt32(kVK_Space), carbonModifiers: UInt32(controlKey | optionKey))

    var display: String {
        var s = ""
        if carbonModifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if carbonModifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if carbonModifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if carbonModifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + HotKeySpec.keyName(keyCode)
    }

    static func carbon(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var m: UInt32 = 0
        if flags.contains(.control) { m |= UInt32(controlKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        return m
    }

    static func keyName(_ code: UInt32) -> String {
        switch Int(code) {
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Escape: return "⎋"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_F1...kVK_F12: return "F\(Int(code) - kVK_F1 + 1)"
        default: break
        }
        // Resolve the character for the current keyboard layout.
        let src = TISCopyCurrentKeyboardLayoutInputSource().takeRetainedValue()
        guard let ptr = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) else { return "?" }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        var dead: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var len = 0
        data.withUnsafeBytes { raw in
            let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress!
            UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                           OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &len, &chars)
        }
        return String(utf16CodeUnits: chars, count: len).uppercased()
    }
}

/// App-wide preferences, persisted in UserDefaults.
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let d = UserDefaults.standard

    @Published var openMode: OpenMode { didSet { d.set(openMode.rawValue, forKey: "openMode") } }
    @Published var hoverDelay: Double { didSet { d.set(hoverDelay, forKey: "hoverDelay") } }
    @Published var closedStyle: ClosedStyle { didSet { d.set(closedStyle.rawValue, forKey: "closedStyle") } }
    @Published var displayMode: DisplayMode { didSet { d.set(displayMode.rawValue, forKey: "displayMode"); NotificationCenter.default.post(name: .crestDisplaysChanged, object: nil) } }
    @Published var toolOrder: [ToolID] { didSet { d.set(toolOrder.map(\.rawValue), forKey: "toolOrder") } }
    @Published var hiddenTools: Set<ToolID> { didSet { d.set(hiddenTools.map(\.rawValue), forKey: "hiddenTools") } }
    @Published var panelSizes: [String: PanelSize] { didSet { d.set(panelSizes.mapValues(\.rawValue), forKey: "panelSizes") } }
    @Published var hotKey: HotKeySpec { didSet { if let data = try? JSONEncoder().encode(hotKey) { d.set(data, forKey: "hotKey") }; HotKeyManager.shared.register(hotKey) } }
    @Published var userName: String { didSet { d.set(userName, forKey: "userName") } }
    @Published var haptics: Bool { didSet { d.set(haptics, forKey: "haptics") } }
    @Published var lastTool: ToolID { didSet { d.set(lastTool.rawValue, forKey: "lastTool") } }

    @Published var launchAtLogin: Bool {
        didSet {
            do {
                if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch { NSLog("Crest: launch at login failed: \(error)") }
        }
    }

    private init() {
        openMode = OpenMode(rawValue: d.string(forKey: "openMode") ?? "") ?? .hover
        hoverDelay = d.object(forKey: "hoverDelay") as? Double ?? 0.12
        closedStyle = ClosedStyle(rawValue: d.string(forKey: "closedStyle") ?? "") ?? .live
        displayMode = DisplayMode(rawValue: d.string(forKey: "displayMode") ?? "") ?? .notched
        let saved = (d.stringArray(forKey: "toolOrder") ?? []).compactMap(ToolID.init(rawValue:))
        // Keep the saved order, and append tools added in newer versions.
        toolOrder = saved + ToolID.allCases.filter { !saved.contains($0) }
        hiddenTools = Set((d.stringArray(forKey: "hiddenTools") ?? []).compactMap(ToolID.init(rawValue:)))
        panelSizes = ((d.dictionary(forKey: "panelSizes") as? [String: String]) ?? [:]).compactMapValues(PanelSize.init(rawValue:))
        if let data = d.data(forKey: "hotKey"), let hk = try? JSONDecoder().decode(HotKeySpec.self, from: data) {
            hotKey = hk
        } else { hotKey = .default }
        userName = d.string(forKey: "userName") ?? (NSFullUserName().split(separator: " ").first.map(String.init) ?? "")
        haptics = d.object(forKey: "haptics") as? Bool ?? true
        lastTool = ToolID(rawValue: d.string(forKey: "lastTool") ?? "") ?? .home
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    var visibleTools: [ToolID] { toolOrder.filter { !hiddenTools.contains($0) } }

    func panelSize(for screen: NSScreen) -> PanelSize { panelSizes[screen.crestKey] ?? .regular }
    func setPanelSize(_ size: PanelSize, for screen: NSScreen) { panelSizes[screen.crestKey] = size }
}

extension Notification.Name {
    static let crestDisplaysChanged = Notification.Name("crestDisplaysChanged")
}

extension NSScreen {
    /// Stable identifier for per-display settings.
    var crestKey: String {
        if let n = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
           let uuid = CGDisplayCreateUUIDFromDisplayID(n.uint32Value)?.takeRetainedValue() {
            return CFUUIDCreateString(nil, uuid) as String
        }
        return localizedName
    }

    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    var hasNotch: Bool { safeAreaInsets.top > 0 }

    /// Size of the hardware notch, or a menu-bar-height pill for displays without one.
    var notchSize: CGSize {
        if hasNotch, let l = auxiliaryTopLeftArea, let r = auxiliaryTopRightArea {
            return CGSize(width: frame.width - l.width - r.width, height: safeAreaInsets.top)
        }
        let menuBar = max(24, frame.maxY - visibleFrame.maxY)
        return CGSize(width: 190, height: min(menuBar, 32))
    }
}

// MARK: - Global hotkey (Carbon; needs no Accessibility permission)

final class HotKeyManager {
    static let shared = HotKeyManager()
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    var action: () -> Void = {}

    func register(_ spec: HotKeySpec) {
        if let ref { UnregisterEventHotKey(ref); self.ref = nil }
        if handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                DispatchQueue.main.async { HotKeyManager.shared.action() }
                return noErr
            }, 1, &type, nil, &handler)
        }
        let id = EventHotKeyID(signature: OSType(0x4352_5354), id: 1) // 'CRST'
        RegisterEventHotKey(spec.keyCode, spec.carbonModifiers, id, GetApplicationEventTarget(), 0, &ref)
    }

    /// Unregisters while the Settings recorder is capturing a new combination.
    func suspend() { if let ref { UnregisterEventHotKey(ref); self.ref = nil } }
}
