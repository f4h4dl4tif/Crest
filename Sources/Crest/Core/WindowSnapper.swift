import AppKit
import ApplicationServices
import SwiftUI

// MARK: - Accessibility permission

enum Accessibility {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Shows the system prompt (once) that sends the user to Privacy & Security › Accessibility.
    @discardableResult
    static func requestIfNeeded() -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
}

// MARK: - Snap zones

enum SnapZone: String, CaseIterable, Identifiable {
    case leftHalf, leftThird, center, maximize, rightThird, rightHalf
    var id: String { rawValue }

    var title: String {
        switch self {
        case .leftHalf: "Left ½"
        case .leftThird: "Left ⅓"
        case .center: "Centre"
        case .maximize: "Fill"
        case .rightThird: "Right ⅓"
        case .rightHalf: "Right ½"
        }
    }

    /// Portion of the screen, in unit coordinates (origin top-left).
    var unitRect: CGRect {
        switch self {
        case .leftHalf: CGRect(x: 0, y: 0, width: 0.5, height: 1)
        case .leftThird: CGRect(x: 0, y: 0, width: 1.0 / 3, height: 1)
        case .center: CGRect(x: 1.0 / 6, y: 0, width: 2.0 / 3, height: 1)
        case .maximize: CGRect(x: 0, y: 0, width: 1, height: 1)
        case .rightThird: CGRect(x: 2.0 / 3, y: 0, width: 1.0 / 3, height: 1)
        case .rightHalf: CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
        }
    }
}

// MARK: - Window snapper

/// Detects when another app's window is being dragged (by watching its AX position while
/// the mouse is down) and moves/resizes it when it is dropped on a snap zone in the notch.
final class WindowSnapper {
    static let shared = WindowSnapper()
    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "windowSnapping") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "windowSnapping") }
    }

    private(set) var isWindowDrag = false
    private var candidate: AXUIElement?
    private var startPosition: CGPoint?
    private var lastCheck = Date.distantPast

    func mouseDown(at p: NSPoint) {
        reset()
        guard enabled, Accessibility.isTrusted else { return }
        guard let window = Self.window(atCocoaPoint: p), let pos = Self.position(of: window) else { return }
        // Ignore our own windows.
        var pid: pid_t = 0
        AXUIElementGetPid(window, &pid)
        if pid == ProcessInfo.processInfo.processIdentifier { return }
        candidate = window
        startPosition = pos
    }

    /// Called on every drag event; cheap after the first few checks.
    func mouseDragged() {
        guard !isWindowDrag, let window = candidate, let start = startPosition else { return }
        guard Date().timeIntervalSince(lastCheck) > 0.05 else { return }
        lastCheck = Date()
        if let now = Self.position(of: window), hypot(now.x - start.x, now.y - start.y) > 3 {
            isWindowDrag = true
        }
    }

    /// Mouse released: snap if a zone is chosen. Returns true when a window was snapped.
    @discardableResult
    func mouseUp(zone: SnapZone?, on screen: NSScreen) -> Bool {
        defer { reset() }
        guard isWindowDrag, let window = candidate, let zone else { return false }
        // Let the window server finish the drag before we move the window.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            Self.apply(zone, to: window, on: screen)
        }
        return true
    }

    func reset() {
        isWindowDrag = false
        candidate = nil
        startPosition = nil
    }

    // MARK: AX helpers

    private static func window(atCocoaPoint p: NSPoint) -> AXUIElement? {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let system = AXUIElementCreateSystemWide()
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(p.x), Float(primaryHeight - p.y), &element) == .success,
              var current = element else { return nil }
        for _ in 0..<12 {
            var role: CFTypeRef?
            AXUIElementCopyAttributeValue(current, kAXRoleAttribute as CFString, &role)
            if (role as? String) == kAXWindowRole { return current }
            var win: CFTypeRef?
            if AXUIElementCopyAttributeValue(current, kAXWindowAttribute as CFString, &win) == .success, let w = win {
                return (w as! AXUIElement)
            }
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parent) == .success, let par = parent else { return nil }
            current = par as! AXUIElement
        }
        return nil
    }

    private static func position(of window: AXUIElement) -> CGPoint? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &value) == .success, let v = value else { return nil }
        var p = CGPoint.zero
        AXValueGetValue(v as! AXValue, .cgPoint, &p)
        return p
    }

    private static func apply(_ zone: SnapZone, to window: AXUIElement, on screen: NSScreen) {
        let vf = screen.visibleFrame
        let u = zone.unitRect
        let gap: CGFloat = 0
        let cocoa = CGRect(x: vf.minX + vf.width * u.minX + gap,
                           y: vf.maxY - vf.height * (u.minY + u.height) + gap,
                           width: vf.width * u.width - gap * 2,
                           height: vf.height * u.height - gap * 2)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        var origin = CGPoint(x: cocoa.minX, y: primaryHeight - cocoa.maxY)
        var size = cocoa.size
        // Position, size, then position again: some apps clamp size against the old position.
        if let pos = AXValueCreate(.cgPoint, &origin), let sz = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, pos)
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sz)
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, pos)
        }
    }
}

// MARK: - Picker shown in the notch while dragging a window

struct SnapPickerView: View {
    @EnvironmentObject var vm: NotchViewModel

    var body: some View {
        VStack(spacing: 6) {
            Color.clear.frame(height: vm.notch.height - 6)
            HStack(spacing: 6) {
                ForEach(SnapZone.allCases) { zone in
                    tile(zone)
                }
            }
            .padding(.horizontal, 12)
            Text(vm.snapZone.map { "Release to snap \($0.title)" } ?? "Drop the window on a layout")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Palette.secondary)
        }
        .padding(.bottom, 8)
    }

    private func tile(_ zone: SnapZone) -> some View {
        let on = vm.snapZone == zone
        return VStack(spacing: 3) {
            GeometryReader { geo in
                let u = zone.unitRect
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.white.opacity(0.08))
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(on ? Palette.accent : Color.white.opacity(0.45))
                        .frame(width: geo.size.width * u.width - 3, height: geo.size.height * u.height - 3)
                        .offset(x: geo.size.width * u.minX + 1.5, y: geo.size.height * u.minY + 1.5)
                }
            }
            .frame(height: 30)
            Text(zone.title).font(.system(size: 9.5, weight: on ? .semibold : .medium))
                .foregroundStyle(on ? Palette.text : Palette.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(5)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(on ? Palette.cardHover : .clear))
        .scaleEffect(on ? 1.06 : 1)
        .animation(.snappy(duration: 0.15), value: on)
    }
}
