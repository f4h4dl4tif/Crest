import SwiftUI
import AppKit

struct MeetingToolView: View {
    @ObservedObject private var mode = MeetingMode.shared
    @ObservedObject private var prompter = TeleprompterModel.shared
    @ObservedObject private var calendar = EventKitService.shared
    @ObservedObject private var shortcuts = ShortcutsStore.shared
    @State private var showSettings = false

    var body: some View {
        Group {
            if showSettings {
                MeetingSettingsView { withAnimation(.snappy(duration: 0.22)) { showSettings = false } }
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
                main.transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .padding(.bottom, 4)
        .onAppear { shortcuts.refreshIfStale() }
    }

    private var main: some View {
        HStack(alignment: .top, spacing: Metrics.gap) {
            VStack(spacing: 8) {
                hero
                if let error = mode.endError, !mode.isActive {
                    errorNote(error)
                }
                if let next = upcoming {
                    upcomingCard(next)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            checklist.frame(width: 272)
        }
    }

    private var upcoming: UpcomingMeeting? {
        _ = calendar.revision
        return UpcomingMeeting.next()
    }

    // MARK: Hero

    @ViewBuilder private var hero: some View {
        if let session = mode.session {
            activeHero(session)
        } else {
            idleHero
        }
    }

    private var idleHero: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "video.fill")
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Palette.red.opacity(0.9)))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Meeting mode").font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.text)
                    Text(summary).font(.system(size: 11)).foregroundStyle(Palette.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 4)
            Button { mode.start() } label: {
                HStack(spacing: 7) {
                    Image(systemName: "play.fill").font(.system(size: 12, weight: .bold))
                    Text("Start meeting mode").font(.system(size: 13.5, weight: .semibold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity).frame(height: 38)
                .background(Capsule().fill(LinearGradient(colors: [Palette.red, Palette.red.opacity(0.78)],
                                                          startPoint: .top, endPoint: .bottom)))
                .contentShape(Capsule())
            }
            .buttonStyle(PressableStyle())
            Text("End meeting puts everything back the way it was.")
                .font(.system(size: 10)).foregroundStyle(Palette.tertiary)
                .frame(maxWidth: .infinity)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(Palette.card))
    }

    private var summary: String {
        let on = MeetingMode.Step.allCases.filter { $0 == .teleprompter ? false : mode.prefs.enabled($0) }
        if on.isEmpty { return "Starts a meeting timer on the notch." }
        let names = on.map { step -> String in
            switch step {
            case .focus: "Do Not Disturb"
            case .desktop: "clean desktop"
            case .awake: "keep awake"
            case .mirror: "camera check"
            case .teleprompter: "teleprompter"
            }
        }
        return names.joined(separator: " · ")
    }

    private func activeHero(_ session: MeetingMode.Session) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                PulsingDot()
                Text("In meeting").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Palette.red)
                Spacer()
                Text("since \(Fmt.time(session.start))").font(.system(size: 10.5)).foregroundStyle(Palette.tertiary)
            }
            TimelineView(.periodic(from: session.start, by: 1)) { ctx in
                BigNumber(text: Fmt.clock(ctx.date.timeIntervalSince(session.start)), size: 30)
            }
            if mode.recovered {
                Label("Restored after Crest quit", systemImage: "arrow.clockwise")
                    .font(.system(size: 10.5)).foregroundStyle(Palette.orange)
            }
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                if prompter.isPresenting {
                    SecondaryButton(title: "Hide teleprompter", symbol: "text.alignleft") {
                        TeleprompterWindow.shared.dismiss()
                    }
                } else {
                    PrimaryButton(title: "Start teleprompter", symbol: "text.alignleft") { mode.startTeleprompter() }
                }
                IconButton(symbol: "camera.fill", size: 28, help: "Open Mirror") { PanelCommands.shared.open(.mirror) }
                Spacer(minLength: 4)
                PrimaryButton(title: "End meeting", symbol: "stop.fill", tint: Palette.red) { mode.end() }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(Palette.card)
                .overlay(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                    .strokeBorder(Palette.red.opacity(0.35), lineWidth: 1))
        )
    }

    private func errorNote(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(Palette.orange)
            Text(text).font(.system(size: 10.5)).foregroundStyle(Palette.secondary).lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: Metrics.smallRadius, style: .continuous).fill(Palette.orange.opacity(0.1)))
    }

    // MARK: Upcoming

    private func upcomingCard(_ m: UpcomingMeeting) -> some View {
        HStack(spacing: 9) {
            Capsule().fill(m.calendarColor).frame(width: 3, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(m.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
                TimelineView(.periodic(from: .now, by: 30)) { ctx in
                    Text("\(Fmt.time(m.start)) – \(Fmt.time(m.end)) · \(relative(m, now: ctx.date)) · \(m.provider)")
                        .font(.system(size: 10.5)).foregroundStyle(Palette.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if mode.isActive {
                SecondaryButton(title: "Join", symbol: "arrow.up.right") { NSWorkspace.shared.open(m.url) }
            } else {
                SecondaryButton(title: "Join", symbol: nil) { NSWorkspace.shared.open(m.url) }
                PrimaryButton(title: "Start & join", symbol: "video.fill", tint: Palette.red) {
                    mode.start(title: m.title)
                    NSWorkspace.shared.open(m.url)
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(Palette.card))
        .contextMenu { Button("Show in Calendar") { EventKitService.shared.open(m.event) } }
    }

    private func relative(_ m: UpcomingMeeting, now: Date) -> String {
        if m.start <= now { return "now" }
        let mins = Int(ceil(m.start.timeIntervalSince(now) / 60))
        if mins < 60 { return "in \(mins) min" }
        return "in \(Fmt.duration(m.start.timeIntervalSince(now)))"
    }

    // MARK: Checklist

    private var checklist: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                SectionLabel(text: mode.isActive ? "Status" : "Steps", symbol: "checklist")
                Spacer()
                IconButton(symbol: "gearshape", size: 22, help: "Meeting settings") {
                    withAnimation(.snappy(duration: 0.22)) { showSettings = true }
                }
            }
            .padding(.leading, 4)
            VStack(spacing: 1) {
                ForEach(MeetingMode.Step.allCases) { step in
                    StepRow(step: step, mode: mode) {
                        withAnimation(.snappy(duration: 0.22)) { showSettings = true }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(Palette.card))
    }
}

// MARK: - Step row

private struct StepRow: View {
    let step: MeetingMode.Step
    @ObservedObject var mode: MeetingMode
    let openSettings: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: step.symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(enabledLook ? .white : Palette.tertiary)
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(enabledLook ? step.tint.opacity(0.85) : Color.white.opacity(0.06)))
            VStack(alignment: .leading, spacing: 0) {
                Text(step.title).font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(enabledLook ? Palette.text : Palette.secondary)
                detail
            }
            Spacer(minLength: 4)
            trailing
        }
        .padding(.horizontal, 4).padding(.vertical, 3.5)
    }

    private var enabledLook: Bool {
        if mode.isActive {
            if case .skipped = mode.statuses[step] { return false }
            return true
        }
        return step == .teleprompter ? true : mode.prefs.enabled(step)
    }

    @ViewBuilder private var detail: some View {
        if mode.isActive {
            statusText
        } else {
            idleDetail
        }
    }

    @ViewBuilder private var idleDetail: some View {
        switch step {
        case .focus where mode.prefs.focus:
            if let on = mode.onShortcut {
                small("via “\(on)”")
            } else {
                Button(action: openSettings) {
                    Text("Set up Focus shortcuts…").font(.system(size: 10)).foregroundStyle(Palette.orange)
                }.buttonStyle(.plain)
            }
        case .teleprompter:
            small(mode.prefs.autoTeleprompter ? "Auto-starts after \(Int(mode.prefs.teleprompterDelay))s" : "Manual — from the banner")
        default:
            small(mode.prefs.enabled(step) ? step.blurb : "Off")
        }
    }

    @ViewBuilder private var statusText: some View {
        switch mode.statuses[step] ?? .idle {
        case .idle:
            small(step == .teleprompter ? "Ready when you are" : "—")
        case .running(let t):
            if step == .teleprompter, let at = mode.teleprompterAt {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    small("Starts in \(max(0, Int(ceil(at.timeIntervalSince(ctx.date)))))s")
                }
            } else {
                small(t)
            }
        case .done(let t): small(t, tint: Palette.green)
        case .skipped(let t): small(t)
        case .failed(let t):
            Text(t).font(.system(size: 10)).foregroundStyle(Palette.red).lineLimit(2).help(t)
        }
    }

    @ViewBuilder private var trailing: some View {
        if mode.isActive {
            switch mode.statuses[step] ?? .idle {
            case .running:
                if step == .teleprompter {
                    Button("Cancel") { mode.cancelAutoTeleprompter() }
                        .buttonStyle(.plain).font(.system(size: 10, weight: .medium)).foregroundStyle(Palette.secondary)
                } else {
                    ProgressView().controlSize(.mini)
                }
            case .done: icon("checkmark.circle.fill", Palette.green)
            case .failed:
                if step == .focus {
                    Button(action: openSettings) { icon("exclamationmark.circle.fill", Palette.red) }
                        .buttonStyle(.plain).help("Open Focus settings")
                } else {
                    icon("exclamationmark.circle.fill", Palette.red)
                }
            case .skipped: icon("minus.circle", Palette.tertiary)
            case .idle:
                if step == .teleprompter {
                    Button("Start") { mode.startTeleprompter() }
                        .buttonStyle(.plain).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Palette.accent)
                } else {
                    icon("circle", Palette.tertiary)
                }
            }
        } else {
            Toggle("", isOn: Binding(get: { mode.prefs.enabled(step) }, set: { mode.setEnabled(step, $0) }))
                .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                .help(step == .teleprompter ? "Start the teleprompter automatically" : "Include this step")
        }
    }

    private func small(_ t: String, tint: Color = Palette.tertiary) -> some View {
        Text(t).font(.system(size: 10)).foregroundStyle(tint).lineLimit(1)
    }

    private func icon(_ name: String, _ tint: Color) -> some View {
        Image(systemName: name).font(.system(size: 12, weight: .semibold)).foregroundStyle(tint)
    }
}

// MARK: - Settings

private struct MeetingSettingsView: View {
    let back: () -> Void
    @ObservedObject private var mode = MeetingMode.shared
    @ObservedObject private var shortcuts = ShortcutsStore.shared
    @State private var howToOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                IconButton(symbol: "chevron.left", size: 22, help: "Back", action: back)
                Text("Meeting settings").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
                Spacer()
            }
            HStack(alignment: .top, spacing: Metrics.gap) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        focusCard
                        howTo
                    }
                }
                .scrollIndicators(.never)
                .frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 8) {
                    teleprompterCard
                    Spacer(minLength: 0)
                }
                .frame(width: 236)
            }
        }
        .onAppear { shortcuts.refreshIfStale() }
    }

    private var focusCard: some View {
        Card(padding: 10) {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    SectionLabel(text: "Do Not Disturb", symbol: "moon.fill", tint: Palette.purple)
                    Spacer()
                    if shortcuts.loading {
                        ProgressView().controlSize(.mini)
                    } else {
                        IconButton(symbol: "arrow.clockwise", size: 20, help: "Reload shortcuts") { shortcuts.refresh() }
                    }
                }
                Text("macOS doesn't let apps switch Focus directly, so Crest runs two of your shortcuts.")
                    .font(.system(size: 10.5)).foregroundStyle(Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                shortcutRow("Turn on", chosen: mode.prefs.focusOnShortcut, resolved: mode.onShortcut,
                            fallback: MeetingMode.defaultOnName) { mode.prefs.focusOnShortcut = $0 }
                shortcutRow("Turn off", chosen: mode.prefs.focusOffShortcut, resolved: mode.offShortcut,
                            fallback: MeetingMode.defaultOffName) { mode.prefs.focusOffShortcut = $0 }
                if let err = shortcuts.loadError {
                    Text(err).font(.system(size: 10)).foregroundStyle(Palette.red)
                }
            }
        }
    }

    private func shortcutRow(_ label: String, chosen: String?, resolved: String?, fallback: String,
                             set: @escaping (String?) -> Void) -> some View {
        HStack(spacing: 6) {
            Text(label).font(.system(size: 11)).foregroundStyle(Palette.secondary).frame(width: 52, alignment: .leading)
            Menu {
                Button {
                    set(nil)
                } label: {
                    if chosen == nil { Label("Automatic (“\(fallback)”)", systemImage: "checkmark") }
                    else { Text("Automatic (“\(fallback)”)") }
                }
                Divider()
                if shortcuts.names.isEmpty {
                    Text("No shortcuts found")
                }
                ForEach(shortcuts.names, id: \.self) { name in
                    Button {
                        set(name)
                    } label: {
                        if chosen == name { Label(name, systemImage: "checkmark") } else { Text(name) }
                    }
                }
            } label: {
                Text(resolved ?? "Choose a shortcut…")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(resolved == nil ? Palette.orange : Palette.text)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .menuStyle(.borderlessButton)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.06)))
            testButton(resolved)
        }
    }

    @ViewBuilder private func testButton(_ name: String?) -> some View {
        if let name {
            switch mode.testing[name] {
            case .running?:
                ProgressView().controlSize(.mini).frame(width: 34)
            case .done?:
                Image(systemName: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(Palette.green).frame(width: 34)
            case .failed(let msg)?:
                Image(systemName: "exclamationmark.circle.fill").font(.system(size: 12)).foregroundStyle(Palette.red)
                    .frame(width: 34).help(msg)
            default:
                Button("Test") { mode.test(name) }
                    .buttonStyle(.plain).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Palette.accent)
                    .frame(width: 34)
                    .help("Run “\(name)” now")
            }
        } else {
            Color.clear.frame(width: 34, height: 1)
        }
    }

    private var howTo: some View {
        Card(padding: 10) {
            DisclosureGroup(isExpanded: $howToOpen) {
                VStack(alignment: .leading, spacing: 5) {
                    stepText(1, "Open Shortcuts and create a new shortcut named “\(MeetingMode.defaultOnName)”.")
                    stepText(2, "Add the “Set Focus” action. Choose Do Not Disturb and set it to On (Until Turned Off).")
                    stepText(3, "Make a second shortcut, “\(MeetingMode.defaultOffName)”, with “Set Focus” → Do Not Disturb → Off.")
                    stepText(4, "Come back here and press reload. Crest picks them up automatically, or choose any shortcut above.")
                    HStack(spacing: 6) {
                        SecondaryButton(title: "Open Shortcuts", symbol: "square.stack.3d.up.fill") { ShortcutsStore.openApp() }
                        SecondaryButton(title: "Focus settings", symbol: "moon") { SystemToggles.shared.openFocusSettings() }
                    }
                    .padding(.top, 3)
                }
                .padding(.top, 6)
            } label: {
                Text("How to set up").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Palette.text)
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation(.snappy(duration: 0.2)) { howToOpen.toggle() } }
            }
            .tint(Palette.secondary)
        }
    }

    private func stepText(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text("\(n)").font(.system(size: 9.5, weight: .bold)).foregroundStyle(Palette.text)
                .frame(width: 15, height: 15).background(Circle().fill(Palette.purple.opacity(0.6)))
            Text(text).font(.system(size: 10.5)).foregroundStyle(Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var teleprompterCard: some View {
        Card(padding: 10) {
            VStack(alignment: .leading, spacing: 7) {
                SectionLabel(text: "Teleprompter", symbol: "text.alignleft", tint: Palette.accent)
                HStack {
                    Text("Start automatically").font(.system(size: 11)).foregroundStyle(Palette.text)
                    Spacer()
                    Toggle("", isOn: $mode.prefs.autoTeleprompter).toggleStyle(.switch).controlSize(.mini).labelsHidden()
                }
                HStack {
                    Text("Delay").font(.system(size: 11)).foregroundStyle(mode.prefs.autoTeleprompter ? Palette.text : Palette.tertiary)
                    Spacer()
                    Text("\(Int(mode.prefs.teleprompterDelay))s").font(.system(size: 11, weight: .medium)).monospacedDigit()
                        .foregroundStyle(Palette.secondary)
                    Stepper("", value: $mode.prefs.teleprompterDelay, in: 3...120, step: 5).labelsHidden().controlSize(.mini)
                }
                .disabled(!mode.prefs.autoTeleprompter)
                Text("Otherwise start it from the banner or the Meeting tab. Your script comes from the Teleprompter tool.")
                    .font(.system(size: 10)).foregroundStyle(Palette.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                SecondaryButton(title: "Edit script", symbol: "pencil") { PanelCommands.shared.open(.teleprompter) }
            }
        }
    }
}

// MARK: - Small pieces

private struct PulsingDot: View {
    @State private var on = false
    var body: some View {
        Circle().fill(Palette.red).frame(width: 7, height: 7)
            .opacity(on ? 0.35 : 1)
            .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: on)
            .onAppear { on = true }
    }
}

private struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.snappy(duration: 0.12), value: configuration.isPressed)
    }
}
