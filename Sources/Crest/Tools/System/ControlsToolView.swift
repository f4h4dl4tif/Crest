import SwiftUI
import AppKit

struct ControlsToolView: View {
    @ObservedObject private var night = NightLight.shared
    @ObservedObject private var awake = KeepAwake.shared
    @ObservedObject private var sys = SystemToggles.shared

    @State private var brightness: Double?
    @State private var keyboard: Double?
    @State private var keyboardAuto = false
    @State private var editingBrightness = false
    @State private var editingKeyboard = false
    @State private var poll: Timer?

    var body: some View {
        GeometryReader { geo in
            let left = min(300, max(240, geo.size.width * 0.42))
            HStack(alignment: .top, spacing: Metrics.gap) {
                NightLightCard(night: night).frame(width: left)
                VStack(spacing: 8) {
                    if let b = brightness {
                        SliderRow(symbolLow: "sun.min.fill", symbolHigh: "sun.max.fill", title: "Display",
                                  value: Binding(get: { b }, set: { v in brightness = v; DisplayBrightness.set(v) }),
                                  tint: Palette.yellow, editing: $editingBrightness)
                    }
                    if let k = keyboard {
                        SliderRow(symbolLow: "light.min", symbolHigh: "light.max", title: "Keyboard",
                                  value: Binding(get: { k }, set: { v in
                                      keyboard = v
                                      if keyboardAuto { keyboardAuto = false; KeyboardBacklight.shared.setAuto(false) }
                                      KeyboardBacklight.shared.setBrightness(v)
                                  }),
                                  tint: Palette.accent, editing: $editingKeyboard) {
                            if KeyboardBacklight.shared.supportsAuto {
                                Button {
                                    keyboardAuto.toggle()
                                    KeyboardBacklight.shared.setAuto(keyboardAuto)
                                } label: {
                                    Text("Auto").font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(keyboardAuto ? Palette.text : Palette.tertiary)
                                        .padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(Capsule().fill(keyboardAuto ? Palette.accent.opacity(0.8) : Palette.card))
                                }
                                .buttonStyle(.plain)
                                .help("Adjust the keyboard light automatically in low light")
                            }
                        }
                    }
                    if sys.volumeAvailable {
                        SliderRow(symbolLow: sys.muted ? "speaker.slash.fill" : "speaker.fill", symbolHigh: "speaker.wave.3.fill",
                                  title: "Sound",
                                  value: Binding(get: { sys.muted ? 0 : sys.volume }, set: { sys.setVolume($0) }),
                                  tint: Palette.text, editing: .constant(false)) {
                            Button { sys.setMuted(!sys.muted) } label: {
                                Image(systemName: sys.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(sys.muted ? Palette.red : Palette.tertiary)
                            }
                            .buttonStyle(.plain)
                            .help(sys.muted ? "Unmute" : "Mute")
                        }
                    }
                    HStack(alignment: .top, spacing: 8) {
                        KeepAwakeCard(awake: awake)
                        tileGrid
                    }
                    .frame(maxHeight: .infinity)
                    if let err = sys.automationError {
                        HStack(spacing: 5) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.orange)
                            Text(err).lineLimit(1).foregroundStyle(Palette.secondary)
                            Spacer(minLength: 0)
                            Button("Open") {
                                if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
                                    NSWorkspace.shared.open(u)
                                }
                                sys.automationError = nil
                            }
                            .buttonStyle(.plain).foregroundStyle(Palette.accent)
                        }
                        .font(.system(size: 10.5))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .padding(.bottom, 4)
        .onAppear(perform: startPolling)
        .onDisappear { poll?.invalidate(); poll = nil }
    }

    private var tileGrid: some View {
        Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow {
                ToggleTile(symbol: sys.darkMode ? "moon.fill" : "sun.max.fill", title: "Dark Mode",
                           state: sys.darkMode ? "On" : "Off", on: sys.darkMode) { sys.setDarkMode(!sys.darkMode) }
                ToggleTile(symbol: sys.desktopIconsHidden ? "eye.slash.fill" : "menubar.dock.rectangle",
                           title: "Hide icons", state: sys.desktopIconsHidden ? "Hidden" : "Shown",
                           on: sys.desktopIconsHidden, busy: sys.busy,
                           help: "Hides or shows Desktop icons. Relaunches Finder.") {
                    if sys.desktopIconsHidden {
                        sys.setDesktopIcons(hidden: false)
                    } else {
                        confirmHideIcons()
                    }
                }
            }
            GridRow {
                ToggleTile(symbol: "moon.circle.fill", title: "Focus", state: "Settings", on: false,
                           help: "Open Focus settings (Do Not Disturb)") {
                    sys.openFocusSettings()
                    PanelCommands.shared.close()
                }
                ToggleTile(symbol: "display", title: "Display off", state: "Now", on: false,
                           help: "Turn the display off now") {
                    PanelCommands.shared.close()
                    sys.sleepDisplay()
                }
            }
        }
    }

    /// Hiding icons relaunches Finder, so ask first (once the notch is out of the way).
    private func confirmHideIcons() {
        PanelCommands.shared.close()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            let alert = NSAlert()
            alert.messageText = "Hide desktop icons?"
            alert.informativeText = "Crest turns off Finder's desktop (the CreateDesktop setting) and relaunches Finder. Your files stay in the Desktop folder. Turn this off in Controls to show them again."
            alert.addButton(withTitle: "Hide Icons")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn {
                SystemToggles.shared.setDesktopIcons(hidden: true)
            }
        }
    }

    private func startPolling() {
        sys.refresh()
        readHardware()
        poll?.invalidate()
        let t = Timer(timeInterval: 2, repeats: true) { _ in readHardware() }
        RunLoop.main.add(t, forMode: .common)
        poll = t
    }

    /// Keeps sliders in sync with the brightness keys while the tab is open.
    private func readHardware() {
        if !editingBrightness { brightness = DisplayBrightness.get() }
        if KeyboardBacklight.shared.isSupported {
            if !editingKeyboard { keyboard = KeyboardBacklight.shared.brightness() }
            keyboardAuto = KeyboardBacklight.shared.isAuto()
        } else {
            keyboard = nil
        }
    }
}

// MARK: - Night Light card

private struct NightLightCard: View {
    @ObservedObject var night: NightLight

    var body: some View {
        Card(padding: 11) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: night.prefs.enabled ? "moon.stars.fill" : "moon.stars")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(night.prefs.enabled ? Palette.orange : Palette.secondary)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(night.prefs.enabled ? Palette.orange.opacity(0.18) : Palette.card))
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Night Light").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Palette.text)
                        Text(night.statusText).font(.system(size: 10)).foregroundStyle(Palette.tertiary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(get: { night.prefs.enabled }, set: { night.prefs.enabled = $0 }))
                        .toggleStyle(.switch).controlSize(.small).labelsHidden().tint(Palette.orange)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("Warmth").font(.system(size: 11)).foregroundStyle(Palette.secondary)
                        Spacer()
                        Text("\(Int(night.prefs.kelvin)) K").font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .monospacedDigit().foregroundStyle(Palette.text)
                    }
                    ZStack {
                        Capsule()
                            .fill(LinearGradient(colors: [Color(red: 1, green: 0.98, blue: 0.95), Color(red: 1, green: 0.78, blue: 0.45),
                                                          Color(red: 1, green: 0.55, blue: 0.2)],
                                                 startPoint: .leading, endPoint: .trailing))
                            .frame(height: 4).opacity(0.55)
                        Slider(value: Binding(get: { 8400 - night.prefs.kelvin }, set: { night.prefs.kelvin = (8400 - $0).rounded() }),
                               in: 1900...6500)
                            .controlSize(.mini).tint(.clear)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("Strength").font(.system(size: 11)).foregroundStyle(Palette.secondary)
                        Spacer()
                        Text(Fmt.percent(night.prefs.strength)).font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .monospacedDigit().foregroundStyle(Palette.text)
                    }
                    Slider(value: Binding(get: { night.prefs.strength }, set: { night.prefs.strength = $0 }), in: 0.1...1)
                        .controlSize(.mini).tint(Palette.orange)
                }

                Spacer(minLength: 0)

                HStack(spacing: 6) {
                    Image(systemName: "clock").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.tertiary)
                    Menu {
                        ForEach(NightLight.Schedule.allCases, id: \.self) { s in
                            Button { night.prefs.schedule = s } label: {
                                if night.prefs.schedule == s { Label(s.title, systemImage: "checkmark") } else { Text(s.title) }
                            }
                        }
                    } label: {
                        Text(night.prefs.schedule.title).font(.system(size: 11, weight: .medium))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    Spacer(minLength: 0)
                    if night.prefs.schedule == .sunset, let (from, to) = night.window() {
                        Text("\(hm(from)) – \(hm(to))").font(.system(size: 10.5, design: .rounded)).monospacedDigit()
                            .foregroundStyle(Palette.tertiary)
                    }
                }
                if night.prefs.schedule == .custom {
                    HStack(spacing: 6) {
                        timeField("From", minutes: Binding(get: { night.prefs.fromMinutes }, set: { night.prefs.fromMinutes = $0 }))
                        timeField("To", minutes: Binding(get: { night.prefs.toMinutes }, set: { night.prefs.toMinutes = $0 }))
                    }
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxHeight: .infinity)
    }

    private func hm(_ m: Int) -> String { String(format: "%02d:%02d", (m / 60) % 24, m % 60) }

    private func timeField(_ label: String, minutes: Binding<Int>) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.system(size: 10.5)).foregroundStyle(Palette.tertiary)
            DatePicker("", selection: Binding(get: {
                Calendar.current.startOfDay(for: Date()).addingTimeInterval(TimeInterval(minutes.wrappedValue * 60))
            }, set: { d in
                let c = Calendar.current.dateComponents([.hour, .minute], from: d)
                minutes.wrappedValue = (c.hour ?? 0) * 60 + (c.minute ?? 0)
            }), displayedComponents: .hourAndMinute)
            .labelsHidden()
            .datePickerStyle(.field)
            .controlSize(.small)
        }
    }
}

// MARK: - Keep awake card

private struct KeepAwakeCard: View {
    @ObservedObject var awake: KeepAwake
    private let options: [(Int?, String)] = [(15, "15m"), (60, "1h"), (180, "3h"), (nil, "∞")]

    var body: some View {
        Card(padding: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 7) {
                    Button { awake.active ? awake.stop() : awake.start(minutes: 60) } label: {
                        Image(systemName: awake.active ? "cup.and.saucer.fill" : "cup.and.saucer")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(awake.active ? .white : Palette.secondary)
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(awake.active ? Palette.accent : Palette.card))
                    }
                    .buttonStyle(.plain)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Keep Awake").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            Text(status(ctx.date)).font(.system(size: 10)).monospacedDigit().foregroundStyle(Palette.tertiary).lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 0)
                HStack(spacing: 3) {
                    ForEach(options.indices, id: \.self) { i in
                        let (mins, label) = options[i]
                        let selected = awake.active && awake.chosenMinutes == mins
                        Button {
                            selected ? awake.stop() : awake.start(minutes: mins)
                        } label: {
                            Text(label).font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(selected ? Palette.text : Palette.secondary)
                                .frame(maxWidth: .infinity).padding(.vertical, 4)
                                .background(Capsule().fill(selected ? Palette.accent.opacity(0.85) : Color.white.opacity(0.06)))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxHeight: .infinity)
        .help("Prevents the display from sleeping")
    }

    private func status(_ now: Date) -> String {
        guard awake.active else { return "Off" }
        guard let until = awake.until else { return "On indefinitely" }
        let left = until.timeIntervalSince(now)
        return left > 3600 ? "\(Fmt.duration(left)) left" : "\(Fmt.clock(left)) left"
    }
}

// MARK: - Shared pieces

private struct SliderRow<Accessory: View>: View {
    let symbolLow: String
    let symbolHigh: String
    let title: String
    @Binding var value: Double
    var tint: Color
    @Binding var editing: Bool
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.secondary).frame(width: 56, alignment: .leading)
            Image(systemName: symbolLow).font(.system(size: 9.5)).foregroundStyle(Palette.tertiary).frame(width: 12)
            Slider(value: $value, in: 0...1) { e in editing = e }
                .controlSize(.mini)
                .tint(tint)
            Image(systemName: symbolHigh).font(.system(size: 10.5)).foregroundStyle(Palette.tertiary).frame(width: 14)
            Text("\(Int((value * 100).rounded()))").font(.system(size: 10.5, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(Palette.text).frame(width: 24, alignment: .trailing)
            accessory
        }
        .padding(.horizontal, 10).frame(height: 32)
        .background(RoundedRectangle(cornerRadius: Metrics.smallRadius + 2, style: .continuous).fill(Palette.card))
    }
}

extension SliderRow where Accessory == EmptyView {
    init(symbolLow: String, symbolHigh: String, title: String, value: Binding<Double>, tint: Color, editing: Binding<Bool>) {
        self.init(symbolLow: symbolLow, symbolHigh: symbolHigh, title: title, value: value, tint: tint, editing: editing) { EmptyView() }
    }
}

private struct ToggleTile: View {
    let symbol: String
    let title: String
    let state: String
    let on: Bool
    var busy = false
    var help: String = ""
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                ZStack {
                    Circle().fill(on ? Palette.accent : Color.white.opacity(0.1))
                    if busy {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(on ? .white : Palette.text.opacity(0.85))
                    }
                }
                .frame(width: 24, height: 24)
                Text(title).font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.text)
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: Metrics.cardRadius - 2, style: .continuous).fill(hover ? Palette.cardHover : Palette.card))
            .contentShape(RoundedRectangle(cornerRadius: Metrics.cardRadius - 2, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .onHover { hover = $0 }
        .help(help.isEmpty ? "\(title): \(state)" : "\(help) (\(state))")
    }
}
