import SwiftUI
import AppKit

struct AlertsToolView: View {
    @ObservedObject private var settings = AmbientSettings.shared
    @ObservedObject private var live = LiveActivityCenter.shared
    @ObservedObject private var keys = MediaKeyTap.shared
    @ObservedObject private var messages = MessagesWatcher.shared
    @ObservedObject private var calls = CallDetector.shared
    @ObservedObject private var ek = EventKitService.shared
    @State private var poll: Timer?

    var body: some View {
        GeometryReader { geo in
            let right = min(250, max(200, geo.size.width * 0.34))
            HStack(alignment: .top, spacing: Metrics.gap) {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 8) {
                        notchAlerts
                        hudSection
                        devicesSection
                    }
                    .padding(.bottom, 4)
                }
                recent.frame(width: right)
            }
        }
        .onAppear {
            refresh()
            let t = Timer(timeInterval: 1.5, repeats: true) { _ in refresh() }
            RunLoop.main.add(t, forMode: .common)
            poll = t
        }
        .onDisappear { poll?.invalidate(); poll = nil }
    }

    private func refresh() {
        keys.refreshTrust()
        messages.refreshAccess()
        ek.refreshAccess()
    }

    // MARK: Sections

    private var notchAlerts: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel(text: "Notifications in the notch", symbol: "bell.badge")
            Card(padding: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    AmbientToggleRow(symbol: "calendar", tint: Palette.red, title: "Calendar alerts",
                                     detail: calendarDetail, isOn: $settings.calendarAlerts) {
                        if ek.calendarAccess != .granted {
                            Button(ek.calendarAccess == .notDetermined ? "Allow" : "Settings") {
                                if ek.calendarAccess == .notDetermined { ek.requestCalendarAccess() }
                                else { EventKitService.openPrivacySettings("Privacy_Calendars") }
                            }
                            .buttonStyle(.plain).font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.accent)
                        }
                    }
                    if settings.calendarAlerts {
                        HStack(spacing: 6) {
                            Text("Alert me").font(.system(size: 10.5)).foregroundStyle(Palette.tertiary)
                            PillTabs(selection: $settings.calendarLeadMinutes,
                                     options: AmbientSettings.leadOptions.map { ($0, "\($0) min") }, compact: true)
                            Text("before").font(.system(size: 10.5)).foregroundStyle(Palette.tertiary)
                        }
                        .padding(.leading, 31)
                        .padding(.bottom, 2)
                    }
                    divider
                    AmbientToggleRow(symbol: "message.fill", tint: Palette.green, title: "Messages",
                                     detail: "New iMessages and texts, with a Reply button", isOn: $settings.messages)
                    if settings.messages && !messages.hasFullDiskAccess {
                        permissionCard(symbol: "lock.fill",
                                       text: "Crest needs Full Disk Access to read new messages. Nothing leaves your Mac.",
                                       button: "Open Settings") { MessagesWatcher.openFullDiskAccessSettings() }
                    } else if settings.messages, let err = messages.lastError {
                        Text(err).font(.system(size: 10.5)).foregroundStyle(Palette.orange).padding(.leading, 31)
                    }
                    divider
                    AmbientToggleRow(symbol: "phone.fill", tint: Palette.green, title: "Incoming calls",
                                     detail: "Detects the FaceTime call notification while FaceTime is open. macOS has no call API, so it can miss calls.",
                                     isOn: $settings.calls) {
                        StatusTag(text: calls.watching ? "Watching" : "Best-effort",
                                  tint: calls.watching ? Palette.green : Palette.secondary)
                    }
                }
            }
        }
    }

    private var calendarDetail: String {
        switch ek.calendarAccess {
        case .granted: return "Upcoming events, with Join for Zoom, Meet, Teams and more"
        case .notDetermined: return "Needs calendar access"
        case .denied: return "Calendar access is off in System Settings"
        }
    }

    private var hudSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel(text: "Volume & brightness", symbol: "speaker.wave.2")
            Card(padding: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    AmbientToggleRow(symbol: "speaker.wave.2.fill", tint: Palette.accent, title: "Volume HUD",
                                     detail: "Show volume changes on the notch", isOn: $settings.volumeHUD)
                    divider
                    AmbientToggleRow(symbol: "sun.max.fill", tint: Palette.yellow, title: "Replace system HUD",
                                     detail: replaceDetail, isOn: $settings.replaceSystemHUD) {
                        if settings.replaceSystemHUD {
                            if keys.trusted {
                                StatusTag(text: keys.active ? "Active" : "Starting…", tint: keys.active ? Palette.green : Palette.secondary)
                            } else {
                                Button("Grant") {
                                    if !Accessibility.requestIfNeeded() { Accessibility.openSettings() }
                                }
                                .buttonStyle(.plain).font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.accent)
                            }
                        }
                    }
                }
            }
        }
    }

    private var replaceDetail: String {
        if settings.replaceSystemHUD && !keys.trusted {
            return "Needs Accessibility access to intercept the volume and brightness keys"
        }
        return "Volume, brightness and keyboard keys show here instead of the macOS overlay. ⌥⇧ for fine steps."
    }

    private var devicesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel(text: "Devices", symbol: "battery.75percent")
            Card(padding: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    AmbientToggleRow(symbol: "airpods", tint: Palette.accent, title: "Device banners",
                                     detail: "AirPods, mice and keyboards connecting, with battery", isOn: $settings.deviceBanners)
                    divider
                    AmbientToggleRow(symbol: "bolt.fill", tint: Palette.green, title: "Charging animation",
                                     detail: "Plugging in and unplugging the charger", isOn: $settings.chargingAnimation)
                    divider
                    AmbientToggleRow(symbol: "battery.25percent", tint: Palette.red, title: "Low battery warnings",
                                     detail: "At 20% and 10%", isOn: $settings.lowBatteryWarnings)
                    divider
                    AmbientToggleRow(symbol: "mic.fill", tint: Palette.orange, title: "Camera & mic banners",
                                     detail: "When an app starts using them", isOn: $settings.privacyBanners)
                }
            }
        }
    }

    private var divider: some View {
        Rectangle().fill(Palette.stroke).frame(height: 1).padding(.leading, 31)
    }

    private func permissionCard(symbol: String, text: String, button: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.orange)
            Text(text).font(.system(size: 10.5)).foregroundStyle(Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            PrimaryButton(title: button, tint: Palette.orange, action: action)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: Metrics.smallRadius, style: .continuous).fill(Palette.orange.opacity(0.1)))
        .padding(.leading, 31)
    }

    // MARK: Recent

    private var recent: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel(text: "Recent", symbol: "clock")
            Card(padding: 8) {
                if live.bannerHistory.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "bell.slash").font(.system(size: 18, weight: .light)).foregroundStyle(Palette.tertiary)
                        Text("No alerts yet").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Palette.secondary)
                        Text("Alerts shown under the notch appear here.")
                            .font(.system(size: 10.5)).foregroundStyle(Palette.tertiary).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 7) {
                            ForEach(Array(live.bannerHistory.enumerated()), id: \.offset) { _, item in
                                HStack(alignment: .top, spacing: 7) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(item.title).font(.system(size: 11.5, weight: .medium))
                                            .foregroundStyle(Palette.text).lineLimit(1)
                                        if let sub = item.subtitle, !sub.isEmpty {
                                            Text(sub).font(.system(size: 10.5)).foregroundStyle(Palette.secondary).lineLimit(2)
                                        }
                                    }
                                    Spacer(minLength: 4)
                                    Text(Fmt.age(item.date) == "now" ? "now" : Fmt.time(item.date))
                                        .font(.system(size: 10, design: .rounded)).monospacedDigit()
                                        .foregroundStyle(Palette.tertiary)
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity)
        }
    }
}
