import SwiftUI
import AppKit

struct DevicesToolView: View {
    @ObservedObject private var power = PowerMonitor.shared
    @ObservedObject private var bt = BluetoothMonitor.shared
    @ObservedObject private var privacy = PrivacyMonitor.shared
    @ObservedObject private var settings = AmbientSettings.shared

    var body: some View {
        GeometryReader { geo in
            let left = min(270, max(220, geo.size.width * 0.36))
            HStack(alignment: .top, spacing: Metrics.gap) {
                VStack(spacing: 8) {
                    MacBatteryCard(state: power.state)
                    PrivacyNowCard(privacy: privacy)
                        .frame(maxHeight: .infinity, alignment: .top)
                }
                .frame(width: left)

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 8) {
                        bluetoothSection
                        logSection
                        settingsSection
                    }
                    .padding(.bottom, 4)
                }
            }
        }
        .onAppear {
            bt.setVisible(true)
            power.refresh()
        }
        .onDisappear { bt.setVisible(false) }
    }

    // MARK: Bluetooth

    private var bluetoothSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                SectionLabel(text: "Bluetooth", symbol: "dot.radiowaves.left.and.right")
                Spacer()
                if bt.loading { ProgressView().controlSize(.mini) }
                IconButton(symbol: "arrow.clockwise", size: 20, help: "Refresh batteries") { bt.refresh() }
            }
            if bt.devices.isEmpty {
                Card(padding: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "airpods").font(.system(size: 14)).foregroundStyle(Palette.tertiary)
                        Text(bt.loading ? "Looking for accessories…" : "No Bluetooth accessories connected")
                            .font(.system(size: 11.5)).foregroundStyle(Palette.secondary)
                    }
                }
            } else {
                Card(padding: 4) {
                    VStack(spacing: 0) {
                        ForEach(bt.devices) { DeviceRow(device: $0) }
                    }
                }
            }
        }
    }

    // MARK: Log

    private var logSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                SectionLabel(text: "Camera & microphone history", symbol: "clock")
                Spacer()
                if !privacy.log.isEmpty {
                    Button("Clear") { privacy.clearLog() }
                        .buttonStyle(.plain).font(.system(size: 10.5, weight: .medium)).foregroundStyle(Palette.tertiary)
                }
            }
            Card(padding: 8) {
                if privacy.log.isEmpty {
                    Text("Nothing yet. Each time an app starts or stops using the camera or microphone, it's listed here.")
                        .font(.system(size: 11)).foregroundStyle(Palette.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(spacing: 5) {
                        ForEach(privacy.log) { e in
                            HStack(spacing: 7) {
                                Image(systemName: e.device == "camera" ? "video.fill" : "mic.fill")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(e.started ? (e.device == "camera" ? Palette.green : Palette.orange) : Palette.tertiary)
                                    .frame(width: 14)
                                Text(e.app.isEmpty ? (e.device == "camera" ? "Camera" : "Microphone") : e.app)
                                    .font(.system(size: 11.5, weight: .medium)).foregroundStyle(Palette.text).lineLimit(1)
                                Text(e.started ? "started" : "stopped")
                                    .font(.system(size: 11)).foregroundStyle(Palette.tertiary)
                                Spacer(minLength: 4)
                                Text(Self.logTime(e.date))
                                    .font(.system(size: 10.5, design: .rounded)).monospacedDigit().foregroundStyle(Palette.tertiary)
                            }
                        }
                    }
                }
            }
        }
    }

    private static func logTime(_ d: Date) -> String {
        Calendar.current.isDateInToday(d) ? Fmt.time(d) : Fmt.day(d, format: "d MMM") + " " + Fmt.time(d)
    }

    // MARK: Settings

    private var settingsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel(text: "Notch banners", symbol: "bell")
            Card(padding: 8) {
                VStack(spacing: 2) {
                    AmbientToggleRow(symbol: "airpods", tint: Palette.accent, title: "Device banners",
                                     detail: "When AirPods, a mouse or a keyboard connects", isOn: $settings.deviceBanners)
                    AmbientToggleRow(symbol: "bolt.fill", tint: Palette.green, title: "Charging animation",
                                     detail: "When you plug in or unplug the charger", isOn: $settings.chargingAnimation)
                    AmbientToggleRow(symbol: "battery.25percent", tint: Palette.red, title: "Low battery warnings",
                                     detail: "At 20% and 10%", isOn: $settings.lowBatteryWarnings)
                    AmbientToggleRow(symbol: "mic.fill", tint: Palette.orange, title: "Camera & mic banners",
                                     detail: "When an app starts using them", isOn: $settings.privacyBanners)
                }
            }
        }
    }
}

// MARK: - Mac battery

private struct MacBatteryCard: View {
    let state: PowerMonitor.State

    var body: some View {
        Card(padding: 12) {
            if !state.hasBattery {
                HStack(spacing: 10) {
                    Image(systemName: "powerplug.fill").font(.system(size: 18)).foregroundStyle(Palette.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Power adapter").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
                        Text("This Mac has no battery").font(.system(size: 11)).foregroundStyle(Palette.secondary)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: PowerMonitor.batterySymbol(state.level, charging: state.charging))
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(tint)
                            .symbolRenderingMode(.hierarchical)
                        BigNumber(text: "\(Int((state.level * 100).rounded()))%", size: 24)
                        Spacer(minLength: 0)
                        if state.onAC {
                            StatusTag(text: state.charging ? "Charging" : "Plugged in", tint: Palette.green)
                        }
                    }
                    ProgressBar(value: state.level, tint: tint, height: 5)
                    Text(statusLine).font(.system(size: 11)).foregroundStyle(Palette.secondary).lineLimit(1)
                    HStack(spacing: 6) {
                        detail("Health", state.healthPercent.map { "\($0)%" } ?? (state.condition ?? "—"))
                        detail("Cycles", state.cycleCount.map(String.init) ?? "—")
                        detail("Temp", state.temperature.map { String(format: "%.0f°", $0) } ?? "—")
                    }
                }
            }
        }
    }

    private var tint: Color {
        if state.onAC { return Palette.green }
        return state.level <= 0.1 ? Palette.red : (state.level <= 0.2 ? Palette.orange : Palette.text)
    }

    private var statusLine: String {
        if state.charging {
            return state.minutesToFull.map { "Full in \(Fmt.duration(TimeInterval($0 * 60)))" } ?? "Charging"
        }
        if state.onAC {
            return state.charged || state.level >= 0.995 ? "Fully charged" : "Charging on hold"
        }
        return state.minutesToEmpty.map { "\(Fmt.duration(TimeInterval($0 * 60))) left" } ?? "Calculating time left…"
    }

    private func detail(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.system(size: 9.5, weight: .medium)).foregroundStyle(Palette.tertiary)
            Text(value).font(.system(size: 11.5, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(Palette.text).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Camera & mic now

private struct PrivacyNowCard: View {
    @ObservedObject var privacy: PrivacyMonitor

    var body: some View {
        Card(padding: 10) {
            VStack(alignment: .leading, spacing: 7) {
                SectionLabel(text: "Camera & microphone")
                row(symbol: "video.fill", tint: Palette.green, title: "Camera", on: privacy.cameraInUse,
                    app: privacy.cameraApp, unknownText: "App not identified")
                row(symbol: "mic.fill", tint: Palette.orange, title: "Microphone", on: privacy.micInUse,
                    app: privacy.micApps.map(\.name).joined(separator: ", "),
                    unknownText: privacy.attributionSupported ? "App not identified" : "App shown on macOS 14.4+")
            }
        }
    }

    private func row(symbol: String, tint: Color, title: String, on: Bool, app: String, unknownText: String) -> some View {
        HStack(spacing: 8) {
            ZStack {
                Circle().fill(on ? tint.opacity(0.2) : Palette.card)
                Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(on ? tint : Palette.tertiary)
            }
            .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Palette.text)
                Text(on ? (app.isEmpty ? unknownText : app) : "Not in use")
                    .font(.system(size: 10.5)).foregroundStyle(on ? Palette.secondary : Palette.tertiary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if on { Circle().fill(tint).frame(width: 6, height: 6) }
        }
    }
}

// MARK: - Device row

private struct DeviceRow: View {
    let device: BTDevice

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: device.symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.text)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Palette.card))
            Text(device.name).font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.text).lineLimit(1)
            Spacer(minLength: 6)
            if device.left != nil || device.right != nil || (device.caseLevel != nil && device.main == nil) {
                HStack(spacing: 8) {
                    if let l = device.left { MiniBattery(label: "L", level: l) }
                    if let r = device.right { MiniBattery(label: "R", level: r) }
                    if let c = device.caseLevel { MiniBattery(label: "Case", level: c) }
                }
            } else if let m = device.main {
                MiniBattery(label: nil, level: m)
            } else {
                Text("Connected").font(.system(size: 10.5)).foregroundStyle(Palette.tertiary)
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 5)
        .hoverHighlight()
    }
}
