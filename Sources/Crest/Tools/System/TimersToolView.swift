import SwiftUI

struct TimersToolView: View {
    enum Tab: String { case timer, stopwatch, pomodoro }
    @AppStorage("crest.timers.tab") private var tab: Tab = .timer
    @ObservedObject private var service = TimerService.shared

    var body: some View {
        GeometryReader { geo in
            let side: CGFloat = geo.size.width > 700 ? 230 : (geo.size.width > 620 ? 205 : 188)
            HStack(alignment: .top, spacing: Metrics.gap) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        PillTabs(selection: $tab, options: [(.timer, "Timer"), (.stopwatch, "Stopwatch"), (.pomodoro, "Pomodoro")])
                        Spacer(minLength: 0)
                        runningBadges
                    }
                    Group {
                        switch tab {
                        case .timer: CountdownPane()
                        case .stopwatch: StopwatchPane()
                        case .pomodoro: PomodoroPane()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                VStack(spacing: Metrics.gap) {
                    WaterCard()
                    FocusSoundCard()
                }
                .frame(width: side)
            }
        }
    }

    /// Small dots on the tabs that are running in the background.
    @ViewBuilder private var runningBadges: some View {
        HStack(spacing: 6) {
            if tab != .timer && !service.timerIdle { badge("timer", Palette.orange) { tab = .timer } }
            if tab != .stopwatch && !service.swIdle { badge("stopwatch", Palette.yellow) { tab = .stopwatch } }
            if tab != .pomodoro && !service.pomoIdle { badge(service.phase.symbol, service.phase.tint) { tab = .pomodoro } }
        }
    }

    private func badge(_ symbol: String, _ tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(tint)
                .frame(width: 22, height: 22)
                .background(Circle().fill(tint.opacity(0.16)))
        }
        .buttonStyle(.plain)
        .help("Running in the background")
    }
}

// MARK: - Ring

private struct TimerRing<Center: View>: View {
    let progress: Double
    var tint: Color
    var lineWidth: CGFloat = 7
    @ViewBuilder var center: Center
    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.08), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.0001, min(1, progress)))
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: tint.opacity(0.45), radius: 6)
            center
        }
        .padding(lineWidth / 2)
    }
}

private struct ControlButton: View {
    let symbol: String
    var tint: Color = Palette.card
    var fg: Color = Palette.text
    var size: CGFloat = 36
    var help: String = ""
    var disabled = false
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.38, weight: .bold))
                .foregroundStyle(fg.opacity(disabled ? 0.35 : 1))
                .frame(width: size, height: size)
                .background(Circle().fill(tint.opacity(hover && !disabled ? 1 : 0.85)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { hover = $0 }
        .help(help)
    }
}

// MARK: - Countdown

private struct CountdownPane: View {
    @ObservedObject private var s = TimerService.shared
    @State private var custom = ""
    private let presets: [Double] = [5, 10, 15, 25]

    var body: some View {
        GeometryReader { geo in
            let ring = min(geo.size.height - 4, geo.size.width * 0.42, 190)
            HStack(spacing: 16) {
                TimelineView(.periodic(from: .now, by: s.timerRunning ? 0.25 : 60)) { ctx in
                    let remaining = s.timerRemaining(at: ctx.date)
                    TimerRing(progress: s.timerIdle ? 1 : remaining / max(1, s.timerTotal), tint: Palette.orange) {
                        VStack(spacing: 2) {
                            Text(Fmt.clock(remaining))
                                .font(.system(size: ring * 0.2, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(s.timerPaused != nil ? Palette.secondary : Palette.text)
                                .contentTransition(.numericText(countsDown: true))
                            Text(statusText(remaining))
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(Palette.tertiary)
                        }
                    }
                }
                .frame(width: ring, height: ring)

                VStack(alignment: .leading, spacing: 10) {
                    SectionLabel(text: "Presets", symbol: "timer")
                    HStack(spacing: 6) {
                        ForEach(presets, id: \.self) { m in
                            SecondaryButton(title: "\(Int(m))m", active: s.timerTotal == m * 60 && !s.timerIdle) {
                                s.startTimer(minutes: m)
                            }
                        }
                    }
                    HStack(spacing: 6) {
                        PanelTextField(placeholder: "min", text: $custom, symbol: "pencil") { startCustom() }
                            .frame(width: 92)
                        SecondaryButton(title: "Start", symbol: "play.fill") { startCustom() }
                            .opacity(custom.isEmpty ? 0.5 : 1)
                            .disabled(custom.isEmpty)
                    }
                    Spacer(minLength: 0)
                    HStack(spacing: 10) {
                        ControlButton(symbol: "arrow.counterclockwise", help: "Reset", disabled: s.timerIdle) { s.resetTimer() }
                        if s.timerRunning {
                            ControlButton(symbol: "pause.fill", tint: Palette.orange, size: 44, help: "Pause") { s.pauseTimer() }
                        } else {
                            ControlButton(symbol: "play.fill", tint: Palette.orange, size: 44, help: "Start") { s.startTimer() }
                        }
                        ControlButton(symbol: "plus", help: "Add a minute") { s.addToTimer(60) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }
            .frame(maxHeight: .infinity)
        }
    }

    private func statusText(_ remaining: TimeInterval) -> String {
        if s.timerRunning {
            return "Ends " + Fmt.time(Date().addingTimeInterval(remaining))
        }
        if s.timerPaused != nil { return "Paused" }
        return Fmt.duration(s.timerTotal)
    }

    private func startCustom() {
        let value = Double(custom.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)) ?? 0
        guard value > 0 else { return }
        s.startTimer(minutes: min(value, 24 * 60))
        custom = ""
    }
}

// MARK: - Stopwatch

private struct StopwatchPane: View {
    @ObservedObject private var s = TimerService.shared

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(spacing: 12) {
                Spacer(minLength: 0)
                TimelineView(.animation(minimumInterval: 1 / 30, paused: !s.swRunning)) { ctx in
                    Text(Self.precise(s.swElapsed(at: ctx.date)))
                        .font(.system(size: 44, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(s.swPaused != nil ? Palette.secondary : Palette.text)
                        .lineLimit(1).minimumScaleFactor(0.5)
                }
                HStack(spacing: 12) {
                    if s.swRunning {
                        ControlButton(symbol: "flag.fill", help: "Lap") { s.lap() }
                        ControlButton(symbol: "pause.fill", tint: Palette.yellow, fg: .black, size: 46, help: "Pause") { s.pauseStopwatch() }
                    } else {
                        ControlButton(symbol: "arrow.counterclockwise", help: "Reset", disabled: s.swIdle) { s.resetStopwatch() }
                        ControlButton(symbol: "play.fill", tint: Palette.yellow, fg: .black, size: 46, help: "Start") { s.startStopwatch() }
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)

            lapList.frame(width: 170)
        }
    }

    private var lapList: some View {
        Card(padding: 8) {
            VStack(alignment: .leading, spacing: 4) {
                SectionLabel(text: s.laps.isEmpty ? "Laps" : "Laps · \(s.laps.count)", symbol: "flag")
                if s.laps.isEmpty {
                    Text("Press the flag while running to record a lap.")
                        .font(.system(size: 10.5)).foregroundStyle(Palette.tertiary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    let splits = lapSplits
                    let best = splits.min(), worst = splits.max()
                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 3) {
                            ForEach(Array(splits.enumerated().reversed()), id: \.offset) { i, split in
                                HStack {
                                    Text("Lap \(i + 1)").foregroundStyle(Palette.secondary)
                                    Spacer()
                                    Text(Self.precise(split))
                                        .foregroundStyle(splits.count > 2 && split == best ? Palette.green
                                                         : (splits.count > 2 && split == worst ? Palette.red : Palette.text))
                                }
                                .font(.system(size: 11, weight: .medium, design: .rounded))
                                .monospacedDigit()
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxHeight: .infinity)
    }

    private var lapSplits: [TimeInterval] {
        var prev: TimeInterval = 0
        return s.laps.map { t in defer { prev = t }; return t - prev }
    }

    static func precise(_ t: TimeInterval) -> String {
        let cs = Int((t * 100).rounded(.down))
        let h = cs / 360_000, m = (cs / 6000) % 60, sec = (cs / 100) % 60, c = cs % 100
        return h > 0 ? String(format: "%d:%02d:%02d.%02d", h, m, sec, c) : String(format: "%02d:%02d.%02d", m, sec, c)
    }
}

// MARK: - Pomodoro

private struct PomodoroPane: View {
    @ObservedObject private var s = TimerService.shared
    @ObservedObject private var link = PomodoroTaskLink.shared
    @ObservedObject private var todos = TodosStore.shared
    @State private var showSettings = false

    var body: some View {
        GeometryReader { geo in
            let task = link.task
            let ring = min(geo.size.height - 4 - (task == nil ? 0 : 22), geo.size.width * 0.42, 190)
            HStack(spacing: 16) {
                VStack(spacing: 6) {
                    TimelineView(.periodic(from: .now, by: s.pomoRunning ? 0.25 : 60)) { ctx in
                        let remaining = s.pomoRemaining(at: ctx.date)
                        TimerRing(progress: remaining / max(1, s.duration(of: s.phase)), tint: s.phase.tint) {
                            VStack(spacing: 3) {
                                Label(s.phase.title, systemImage: s.phase.symbol)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(s.phase.tint)
                                Text(Fmt.clock(remaining))
                                    .font(.system(size: ring * 0.2, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(s.pomoPaused != nil ? Palette.secondary : Palette.text)
                                sessionDots
                            }
                        }
                    }
                    .frame(width: ring, height: ring)
                    if let task { linkedTaskLabel(task).frame(width: max(ring, 120)) }
                }

                if showSettings { settings } else { controls }
            }
            .frame(maxHeight: .infinity)
        }
    }

    private var sessionDots: some View {
        let every = max(1, s.config.longEvery)
        let done = s.focusInCycle % every == 0 && s.focusInCycle > 0 && s.phase == .longBreak ? every : s.focusInCycle % every
        return HStack(spacing: 4) {
            ForEach(0..<every, id: \.self) { i in
                Circle().fill(i < done ? Palette.red : Color.white.opacity(0.15)).frame(width: 5, height: 5)
            }
        }
    }

    /// The linked to-do, shown under the ring.
    private func linkedTaskLabel(_ task: TodoItem) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "target").font(.system(size: 9, weight: .bold)).foregroundStyle(Palette.red)
            Text(task.title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.text)
                .lineLimit(1).truncationMode(.tail)
            if task.pomodoros > 0 {
                Text("🍅\(task.pomodoros)")
                    .font(.system(size: 10, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(Palette.secondary)
                    .fixedSize()
            }
        }
        .help(task.pomodoros == 1 ? "1 focus session on this task" : "\(task.pomodoros) focus sessions on this task")
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 9) {
            PomodoroTaskPicker()
            HStack(spacing: 4) {
                ForEach(TimerService.Phase.allCases, id: \.self) { p in
                    SecondaryButton(title: p == .focus ? "Focus" : (p == .shortBreak ? "Short" : "Long"),
                                    active: s.phase == p) { s.selectPhase(p) }
                }
            }
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(s.sessionsToday)").font(.system(size: 20, weight: .semibold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(Palette.text)
                    Text(s.sessionsToday == 1 ? "session today" : "sessions today").font(.system(size: 10)).foregroundStyle(Palette.tertiary)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(Fmt.duration(TimeInterval(s.sessionsToday * s.config.focus * 60)))
                        .font(.system(size: 20, weight: .semibold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(Palette.text)
                    Text("focused").font(.system(size: 10)).foregroundStyle(Palette.tertiary)
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                ControlButton(symbol: "arrow.counterclockwise", help: "Reset cycle") { s.resetPomodoro() }
                if s.pomoRunning {
                    ControlButton(symbol: "pause.fill", tint: s.phase.tint, size: 44, help: "Pause") { s.pausePomodoro() }
                } else {
                    ControlButton(symbol: "play.fill", tint: s.phase.tint, size: 44, help: "Start") { s.startPomodoro() }
                }
                ControlButton(symbol: "forward.end.fill", help: "Skip to next phase") { s.skipPhase() }
                ControlButton(symbol: "slider.horizontal.3", size: 30, help: "Durations") {
                    withAnimation(.snappy(duration: 0.2)) { showSettings = true }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
    }

    private var settings: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    SectionLabel(text: "Durations", symbol: "slider.horizontal.3")
                    Spacer()
                    IconButton(symbol: "checkmark", size: 22, help: "Done") {
                        withAnimation(.snappy(duration: 0.2)) { showSettings = false }
                    }
                }
                stepper("Focus", value: $s.config.focus, range: 5...120, step: 5, unit: "min")
                stepper("Short break", value: $s.config.shortBreak, range: 1...30, step: 1, unit: "min")
                stepper("Long break", value: $s.config.longBreak, range: 5...60, step: 5, unit: "min")
                stepper("Long break every", value: $s.config.longEvery, range: 2...8, step: 1, unit: "")
                Toggle("Start next phase automatically", isOn: $s.config.autoStart)
                    .toggleStyle(.switch).controlSize(.mini)
                    .font(.system(size: 11)).foregroundStyle(Palette.secondary)
                Toggle("Play focus sound during focus", isOn: $s.config.soundDuringFocus)
                    .toggleStyle(.switch).controlSize(.mini)
                    .font(.system(size: 11)).foregroundStyle(Palette.secondary)
                Toggle("Auto-complete the task when the session ends", isOn: $link.autoComplete)
                    .toggleStyle(.switch).controlSize(.mini)
                    .font(.system(size: 11)).foregroundStyle(Palette.secondary)
                    .help("When a focus session finishes, tick off the linked to-do")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func stepper(_ title: String, value: Binding<Int>, range: ClosedRange<Int>, step: Int, unit: String) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 11.5)).foregroundStyle(Palette.secondary)
            Spacer()
            IconButton(symbol: "minus", size: 20) { value.wrappedValue = max(range.lowerBound, value.wrappedValue - step) }
            Text(unit.isEmpty ? "\(value.wrappedValue)" : "\(value.wrappedValue) \(unit)")
                .font(.system(size: 11.5, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(Palette.text)
                .frame(minWidth: 44)
            IconButton(symbol: "plus", size: 20) { value.wrappedValue = min(range.upperBound, value.wrappedValue + step) }
        }
    }
}

// MARK: - Water

private struct WaterCard: View {
    @ObservedObject private var water = WaterReminder.shared

    var body: some View {
        Card(padding: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    SectionLabel(text: "Water", symbol: "drop.fill", tint: Palette.teal)
                    Spacer()
                    Text("goal \(water.state.goal)")
                        .font(.system(size: 10)).foregroundStyle(Palette.tertiary)
                        .contextMenu {
                            ForEach([4, 6, 8, 10, 12], id: \.self) { g in Button("\(g) glasses") { water.setGoal(g) } }
                        }
                }
                HStack(spacing: 8) {
                    IconButton(symbol: "minus", size: 24) { water.add(-1) }
                    VStack(spacing: 0) {
                        Text("\(water.glasses)")
                            .font(.system(size: 22, weight: .semibold, design: .rounded)).monospacedDigit()
                            .foregroundStyle(Palette.text)
                            .contentTransition(.numericText())
                        Text(water.glasses == 1 ? "glass today" : "glasses today")
                            .font(.system(size: 9.5)).foregroundStyle(Palette.tertiary)
                    }
                    .frame(maxWidth: .infinity)
                    IconButton(symbol: "plus", size: 24, tint: Palette.teal) {
                        withAnimation(.snappy) { water.add(1) }
                    }
                }
                ProgressBar(value: Double(water.glasses) / Double(max(1, water.state.goal)), tint: Palette.teal, height: 4)
                HStack(spacing: 4) {
                    Toggle(isOn: Binding(get: { water.state.nudge }, set: { water.setNudge($0) })) {
                        Text("Nudge every").font(.system(size: 10.5)).foregroundStyle(Palette.secondary)
                    }
                    .toggleStyle(.switch).controlSize(.mini)
                    Spacer(minLength: 0)
                    Menu {
                        ForEach(WaterReminder.intervals, id: \.self) { m in
                            Button(m < 60 ? "\(m) min" : (m % 60 == 0 ? "\(m / 60) h" : "\(m / 60)h \(m % 60)m")) { water.setInterval(m) }
                        }
                    } label: {
                        Text(water.state.interval < 60 ? "\(water.state.interval) min" : Fmt.duration(TimeInterval(water.state.interval * 60)))
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.visible)
                    .fixedSize()
                    .foregroundStyle(Palette.text)
                }
            }
        }
    }
}

// MARK: - Focus sounds

private struct FocusSoundCard: View {
    @ObservedObject private var player = FocusSoundPlayer.shared

    var body: some View {
        Card(padding: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    SectionLabel(text: "Focus sound", symbol: "headphones", tint: Palette.purple)
                    Spacer()
                    if player.isPlaying {
                        EqualizerView(tint: Palette.purple, bars: 3).frame(width: 12, height: 10)
                    }
                }
                HStack(spacing: 4) {
                    ForEach(FocusSoundPlayer.Sound.allCases, id: \.self) { snd in
                        Button {
                            player.sound = snd
                            if !player.isPlaying { player.play() }
                        } label: {
                            VStack(spacing: 2) {
                                Image(systemName: snd.symbol).font(.system(size: 11, weight: .semibold))
                                Text(snd.title).font(.system(size: 9, weight: .medium))
                            }
                            .foregroundStyle(player.sound == snd ? Palette.text : Palette.secondary)
                            .frame(maxWidth: .infinity).padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(player.sound == snd ? Palette.purple.opacity(player.isPlaying ? 0.55 : 0.25) : Color.white.opacity(0.04)))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                HStack(spacing: 6) {
                    IconButton(symbol: player.isPlaying ? "pause.fill" : "play.fill", size: 22,
                               tint: Palette.text, active: player.isPlaying) { player.toggle() }
                    Image(systemName: "speaker.fill").font(.system(size: 9)).foregroundStyle(Palette.tertiary)
                    Slider(value: $player.volume, in: 0...1).controlSize(.mini).tint(Palette.purple)
                    Image(systemName: "speaker.wave.3.fill").font(.system(size: 9)).foregroundStyle(Palette.tertiary)
                }
            }
        }
    }
}
