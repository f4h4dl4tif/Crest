import Foundation
import AppKit
import CoreAudio
import AudioToolbox
import SwiftUI

// MARK: - CoreAudio output volume

/// Reads and writes the default output device's volume and mute through CoreAudio.
enum SystemAudio {
    static func defaultDevice(input: Bool = false) -> AudioDeviceID? {
        var addr = AudioObjectPropertyAddress(
            mSelector: input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let err = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return err == noErr && id != kAudioObjectUnknown ? id : nil
    }

    static var volumeAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                   mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    }
    static var muteAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                   mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    }

    static func hasVolume(_ dev: AudioDeviceID) -> Bool {
        var a = volumeAddress
        return AudioObjectHasProperty(dev, &a)
    }

    static func canSetVolume(_ dev: AudioDeviceID) -> Bool {
        var a = volumeAddress
        guard AudioObjectHasProperty(dev, &a) else { return false }
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(dev, &a, &settable) == noErr && settable.boolValue
    }

    static func canMute(_ dev: AudioDeviceID) -> Bool {
        var a = muteAddress
        guard AudioObjectHasProperty(dev, &a) else { return false }
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(dev, &a, &settable) == noErr && settable.boolValue
    }

    static func volume(_ dev: AudioDeviceID) -> Double? {
        var a = volumeAddress
        guard AudioObjectHasProperty(dev, &a) else { return nil }
        var v = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &v) == noErr else { return nil }
        return Double(v)
    }

    static func muted(_ dev: AudioDeviceID) -> Bool {
        var a = muteAddress
        guard AudioObjectHasProperty(dev, &a) else { return false }
        var v = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &v) == noErr else { return false }
        return v != 0
    }

    @discardableResult
    static func setVolume(_ value: Double, on dev: AudioDeviceID) -> Bool {
        var a = volumeAddress
        var v = Float32(min(1, max(0, value)))
        return AudioObjectSetPropertyData(dev, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &v) == noErr
    }

    @discardableResult
    static func setMuted(_ on: Bool, on dev: AudioDeviceID) -> Bool {
        var a = muteAddress
        var v = UInt32(on ? 1 : 0)
        return AudioObjectSetPropertyData(dev, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &v) == noErr
    }

    static func speakerSymbol(volume: Double, muted: Bool) -> String {
        if muted || volume <= 0.001 { return "speaker.slash.fill" }
        if volume < 0.34 { return "speaker.wave.1.fill" }
        if volume < 0.67 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    static func showHUD(volume: Double, muted: Bool) {
        LiveActivityCenter.shared.show(hud: .init(symbol: speakerSymbol(volume: volume, muted: muted),
                                                  value: muted ? 0 : volume, muted: muted))
    }
}

// MARK: - Volume listener

/// Shows the notch HUD whenever the default output's volume or mute changes, from
/// any source (keys, Control Centre, another app). The first read is silent.
final class VolumeMonitor {
    static let shared = VolumeMonitor()

    private var device: AudioDeviceID?
    private var last: (volume: Double, muted: Bool)?
    private var started = false
    private lazy var deviceBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.attach() }
    private lazy var valueBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.valueChanged() }

    func start() {
        guard !started else { return }
        started = true
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                           mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, .main, deviceBlock)
        attach()
    }

    /// (Re)registers on the current default output device.
    private func attach() {
        if let old = device {
            var v = SystemAudio.volumeAddress, m = SystemAudio.muteAddress
            AudioObjectRemovePropertyListenerBlock(old, &v, .main, valueBlock)
            AudioObjectRemovePropertyListenerBlock(old, &m, .main, valueBlock)
        }
        device = SystemAudio.defaultDevice()
        last = nil
        guard let dev = device else { return }
        var v = SystemAudio.volumeAddress, m = SystemAudio.muteAddress
        if AudioObjectHasProperty(dev, &v) { AudioObjectAddPropertyListenerBlock(dev, &v, .main, valueBlock) }
        if AudioObjectHasProperty(dev, &m) { AudioObjectAddPropertyListenerBlock(dev, &m, .main, valueBlock) }
        // Silent baseline read: switching outputs shouldn't flash the HUD.
        last = (SystemAudio.volume(dev) ?? 0, SystemAudio.muted(dev))
    }

    private func valueChanged() {
        guard let dev = device else { return }
        let now = (volume: SystemAudio.volume(dev) ?? 0, muted: SystemAudio.muted(dev))
        defer { last = now }
        guard let prev = last else { return }
        guard abs(prev.volume - now.volume) > 0.0005 || prev.muted != now.muted else { return }
        // Key presses through our own tap already showed it.
        if MediaKeyTap.shared.recentlyHandledVolume { return }
        guard AmbientSettings.shared.volumeHUD else { return }
        SystemAudio.showHUD(volume: now.volume, muted: now.muted)
    }
}

// MARK: - Media key tap

/// Intercepts the volume, brightness and keyboard-light keys (NX_SYSDEFINED events) so the
/// notch HUD replaces the system OSD. Requires Accessibility; disabled by default.
final class MediaKeyTap: ObservableObject {
    static let shared = MediaKeyTap()

    @Published private(set) var active = false
    @Published private(set) var trusted = Accessibility.isTrusted

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var trustTimer: Timer?
    private var lastVolumeKey = Date.distantPast
    private var savedKeyboardLevel: Double = 0.5

    var recentlyHandledVolume: Bool { Date().timeIntervalSince(lastVolumeKey) < 0.4 }

    // NX key types (IOKit/hidsystem/ev_keymap.h).
    private enum Key: Int {
        case soundUp = 0, soundDown = 1, brightnessUp = 2, brightnessDown = 3, mute = 7
        case illuminationUp = 21, illuminationDown = 22, illuminationToggle = 23
    }

    func start() { update() }

    /// Re-reads Accessibility trust (the user may have just granted it in System Settings).
    func refreshTrust() {
        let now = Accessibility.isTrusted
        if now != trusted || (now && AmbientSettings.shared.replaceSystemHUD && tap == nil) { update() }
    }

    /// Installs or removes the tap to match the setting and Accessibility trust.
    func update() {
        trusted = Accessibility.isTrusted
        let want = AmbientSettings.shared.replaceSystemHUD
        if want && trusted {
            install()
        } else {
            uninstall()
        }
        // Accessibility changes aren't broadcast; poll while waiting for the grant (or a revoke).
        if want && trustTimer == nil {
            let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
                guard let self else { return }
                let now = Accessibility.isTrusted
                if now != self.trusted || (now && self.tap == nil) { self.update() }
            }
            RunLoop.main.add(t, forMode: .common)
            trustTimer = t
        } else if !want {
            trustTimer?.invalidate()
            trustTimer = nil
        }
    }

    private func install() {
        guard tap == nil else {
            if let tap, !CGEvent.tapIsEnabled(tap: tap) { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        let mask = CGEventMask(1) << 14 // NX_SYSDEFINED
        let callback: CGEventTapCallBack = { _, type, event, _ in
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                MediaKeyTap.shared.reenable()
                return Unmanaged.passUnretained(event)
            }
            guard type.rawValue == 14 else { return Unmanaged.passUnretained(event) }
            return MediaKeyTap.shared.handle(event) ? nil : Unmanaged.passUnretained(event)
        }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: callback, userInfo: nil) else {
            active = false
            return
        }
        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        tap = port
        source = src
        active = true
    }

    private func uninstall() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
        active = false
    }

    fileprivate func reenable() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    /// Returns true when the event was handled and should be swallowed.
    fileprivate func handle(_ cgEvent: CGEvent) -> Bool {
        guard let ev = NSEvent(cgEvent: cgEvent), ev.type == .systemDefined, ev.subtype.rawValue == 8 else { return false }
        let data1 = ev.data1
        guard let key = Key(rawValue: (data1 & 0xFFFF0000) >> 16) else { return false }
        let down = ((data1 & 0xFF00) >> 8) == 0xA
        let flags = ev.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let fine = flags.contains(.option) && flags.contains(.shift)

        switch key {
        case .soundUp, .soundDown, .mute:
            guard let dev = SystemAudio.defaultDevice() else { return false }
            if key == .mute {
                guard SystemAudio.canMute(dev) else { return false }
            } else {
                guard SystemAudio.canSetVolume(dev) else { return false }
            }
            guard down else { return true }
            lastVolumeKey = Date()
            var vol = SystemAudio.volume(dev) ?? 0
            var muted = SystemAudio.muted(dev)
            if key == .mute {
                muted.toggle()
                SystemAudio.setMuted(muted, on: dev)
            } else {
                vol = Self.step(vol, up: key == .soundUp, fine: fine)
                SystemAudio.setVolume(vol, on: dev)
                if SystemAudio.canMute(dev) {
                    let shouldMute = vol <= 0.001
                    if muted != shouldMute { SystemAudio.setMuted(shouldMute, on: dev); muted = shouldMute }
                }
            }
            SystemAudio.showHUD(volume: vol, muted: muted)
            return true

        case .brightnessUp, .brightnessDown:
            guard let current = DisplayBrightness.get() else { return false }
            guard down else { return true }
            let next = Self.step(current, up: key == .brightnessUp, fine: fine)
            guard DisplayBrightness.set(next) else { return false }
            LiveActivityCenter.shared.show(hud: .init(symbol: next < 0.5 ? "sun.min.fill" : "sun.max.fill",
                                                      value: next, tint: Palette.yellow))
            return true

        case .illuminationUp, .illuminationDown, .illuminationToggle:
            let kb = KeyboardBacklight.shared
            guard kb.isSupported, let current = kb.brightness() else { return false }
            guard down else { return true }
            var next: Double
            if key == .illuminationToggle {
                if current > 0.01 { savedKeyboardLevel = current; next = 0 } else { next = max(0.1, savedKeyboardLevel) }
            } else {
                next = Self.step(current, up: key == .illuminationUp, fine: fine)
            }
            if kb.isAuto() { kb.setAuto(false) }
            kb.setBrightness(next)
            LiveActivityCenter.shared.show(hud: .init(symbol: next <= 0.01 ? "light.min" : "light.max",
                                                      value: next, tint: Palette.accent, muted: next <= 0.01))
            return true
        }
    }

    /// Moves to the next 1/16 (or 1/64 fine) step on the grid, like the system OSD.
    static func step(_ value: Double, up: Bool, fine: Bool) -> Double {
        let n = fine ? 64.0 : 16.0
        let pos = value * n
        let next = up ? (pos + 0.001).rounded(.down) + 1 : (pos - 0.001).rounded(.up) - 1
        return min(1, max(0, next / n))
    }
}
