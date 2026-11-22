import Foundation
import AppKit
import SwiftUI

/// Owns the countdown timer, stopwatch and Pomodoro. Everything is date-based (the
/// state is a handful of dates and remainders), so timers stay exact while the panel is
/// closed, while the Mac sleeps, and across relaunches.
final class TimerService: ObservableObject {
    static let shared = TimerService()

    enum Kind: String, Codable { case timer, stopwatch, pomodoro }

    enum Phase: String, Codable, CaseIterable {
        case focus, shortBreak, longBreak
        var title: String {
            switch self {
            case .focus: "Focus"
            case .shortBreak: "Short break"
            case .longBreak: "Long break"
            }
        }
        var symbol: String {
            switch self {
            case .focus: "brain.head.profile"
            case .shortBreak: "cup.and.saucer.fill"
            case .longBreak: "figure.walk"
            }
        }
        var tint: Color {
            switch self {
            case .focus: Palette.red
            case .shortBreak: Palette.green
            case .longBreak: Palette.teal
            }
        }
    }

    struct PomodoroConfig: Codable, Equatable {
        var focus = 25
        var shortBreak = 5
        var longBreak = 15
        var longEvery = 4
        var autoStart = true
        var soundDuringFocus = false
    }

    // Countdown timer
    @Published private(set) var timerTotal: TimeInterval = 600
    @Published private(set) var timerEnd: Date?
    @Published private(set) var timerPaused: TimeInterval?

    // Stopwatch
    @Published private(set) var swStart: Date?
    @Published private(set) var swPaused: TimeInterval?
    @Published private(set) var laps: [TimeInterval] = []

    // Pomodoro
    @Published var config = PomodoroConfig() {
        didSet {
            guard config != oldValue else { return }
            if pomoEnd == nil && pomoPaused == nil { objectWillChange.send() }
            persist()
        }
    }
    @Published private(set) var phase: Phase = .focus
    @Published private(set) var pomoEnd: Date?
    @Published private(set) var pomoPaused: TimeInterval?
    @Published private(set) var focusInCycle = 0
    @Published private(set) var sessionsToday = 0
    private var sessionsDay = ""

    private var lastStarted: Kind = .timer
    private var ticker: Timer?
    private var activity: NSObjectProtocol?

    private struct Snapshot: Codable {
        var timerTotal: TimeInterval
        var timerEnd: Date?
        var timerPaused: TimeInterval?
        var swStart: Date?
        var swPaused: TimeInterval?
        var laps: [TimeInterval]
        var config: PomodoroConfig
        var phase: Phase
        var pomoEnd: Date?
        var pomoPaused: TimeInterval?
        var focusInCycle: Int
        var sessionsToday: Int
        var sessionsDay: String
        var lastStarted: Kind
    }

    private init() {
        if let s = Store.load(Snapshot.self, from: "timers") {
            timerTotal = s.timerTotal; timerEnd = s.timerEnd; timerPaused = s.timerPaused
            swStart = s.swStart; swPaused = s.swPaused; laps = s.laps
            config = s.config; phase = s.phase; pomoEnd = s.pomoEnd; pomoPaused = s.pomoPaused
            focusInCycle = s.focusInCycle; sessionsToday = s.sessionsToday; sessionsDay = s.sessionsDay
            lastStarted = s.lastStarted
        }
        rollDay()
    }

    /// Called once at launch: finishes anything that expired while the app was not running.
    func resume() {
        let now = Date()
        if let end = timerEnd, end <= now { timerEnd = nil; timerPaused = nil }
        if let end = pomoEnd, end <= now {
            // Silently move on; the session ended while Crest was not running.
            pomoEnd = nil
            pomoPaused = duration(of: phase)
        }
        stateChanged()
    }

    // MARK: Countdown

    var timerIdle: Bool { timerEnd == nil && timerPaused == nil }
    var timerRunning: Bool { timerEnd != nil }

    func timerRemaining(at now: Date = Date()) -> TimeInterval {
        if let end = timerEnd { return max(0, end.timeIntervalSince(now)) }
        return timerPaused ?? timerTotal
    }

    func startTimer(minutes: Double) {
        let secs = max(1, minutes * 60)
        timerTotal = secs
        timerPaused = nil
        timerEnd = Date().addingTimeInterval(secs)
        lastStarted = .timer
        stateChanged()
    }

    func startTimer() {
        let remaining = timerPaused ?? timerTotal
        timerPaused = nil
        timerEnd = Date().addingTimeInterval(remaining)
        lastStarted = .timer
        stateChanged()
    }

    func pauseTimer() {
        guard let end = timerEnd else { return }
        timerPaused = max(0, end.timeIntervalSinceNow)
        timerEnd = nil
        stateChanged()
    }

    func resetTimer() {
        timerEnd = nil; timerPaused = nil
        stateChanged()
    }

    func setTimerDuration(minutes: Double) {
        timerTotal = max(1, minutes * 60)
        if !timerIdle { timerEnd = nil; timerPaused = nil }
        stateChanged()
    }

    func addToTimer(_ seconds: TimeInterval) {
        if let end = timerEnd {
            timerEnd = end.addingTimeInterval(seconds)
            timerTotal += seconds
        } else if let p = timerPaused {
            timerPaused = p + seconds
            timerTotal += seconds
        } else {
            timerTotal = max(60, timerTotal + seconds)
        }
        stateChanged()
    }

    // MARK: Stopwatch

    var swIdle: Bool { swStart == nil && swPaused == nil }
    var swRunning: Bool { swStart != nil }

    func swElapsed(at now: Date = Date()) -> TimeInterval {
        if let s = swStart { return now.timeIntervalSince(s) }
        return swPaused ?? 0
    }

    func startStopwatch() {
        swStart = Date().addingTimeInterval(-(swPaused ?? 0))
        swPaused = nil
        lastStarted = .stopwatch
        stateChanged()
    }

    func pauseStopwatch() {
        guard let s = swStart else { return }
        swPaused = Date().timeIntervalSince(s)
        swStart = nil
        stateChanged()
    }

    func resetStopwatch() {
        swStart = nil; swPaused = nil; laps = []
        stateChanged()
    }

    func lap() {
        guard swRunning else { return }
        laps.append(swElapsed())
        persist()
    }

    // MARK: Pomodoro

    var pomoIdle: Bool { pomoEnd == nil && pomoPaused == nil }
    var pomoRunning: Bool { pomoEnd != nil }

    func duration(of phase: Phase) -> TimeInterval {
        switch phase {
        case .focus: TimeInterval(config.focus * 60)
        case .shortBreak: TimeInterval(config.shortBreak * 60)
        case .longBreak: TimeInterval(config.longBreak * 60)
        }
    }

    func pomoRemaining(at now: Date = Date()) -> TimeInterval {
        if let end = pomoEnd { return max(0, end.timeIntervalSince(now)) }
        return pomoPaused ?? duration(of: phase)
    }

    func startPomodoro() {
        let remaining = pomoPaused ?? duration(of: phase)
        pomoPaused = nil
        pomoEnd = Date().addingTimeInterval(remaining)
        lastStarted = .pomodoro
        stateChanged()
    }

    func pausePomodoro() {
        guard let end = pomoEnd else { return }
        pomoPaused = max(0, end.timeIntervalSinceNow)
        pomoEnd = nil
        stateChanged()
    }

    func resetPomodoro() {
        pomoEnd = nil; pomoPaused = nil
        phase = .focus
        focusInCycle = 0
        stateChanged()
    }

    func skipPhase() {
        advancePhase(completed: false)
    }

    func selectPhase(_ p: Phase) {
        phase = p
        pomoEnd = nil
        pomoPaused = nil
        stateChanged()
    }

    private func advancePhase(completed: Bool) {
        let wasRunning = pomoRunning || completed
        if phase == .focus {
            if completed {
                rollDay()
                sessionsToday += 1
                focusInCycle += 1
            }
            phase = (focusInCycle > 0 && focusInCycle % max(1, config.longEvery) == 0) ? .longBreak : .shortBreak
        } else {
            if phase == .longBreak { focusInCycle = 0 }
            phase = .focus
        }
        if wasRunning && config.autoStart {
            pomoPaused = nil
            pomoEnd = Date().addingTimeInterval(duration(of: phase))
        } else {
            pomoEnd = nil
            pomoPaused = nil
        }
        stateChanged()
    }

    private func rollDay() {
        let today = Self.dayKey()
        if sessionsDay != today { sessionsDay = today; sessionsToday = 0 }
    }

    static func dayKey(_ date: Date = Date()) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: date)
    }

    // MARK: Ticking & completion

    private func stateChanged() {
        persist()
        updateTicker()
        publishLive()
        syncFocusSound()
    }

    private func updateTicker() {
        let needs = timerEnd != nil || pomoEnd != nil
        if needs, ticker == nil {
            let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
            t.tolerance = 0.1
            RunLoop.main.add(t, forMode: .common)
            ticker = t
            // Keep App Nap from delaying completion.
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep],
                                                             reason: "Crest timer running")
        } else if !needs, let t = ticker {
            t.invalidate()
            ticker = nil
            if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
        }
    }

    private func tick() {
        let now = Date()
        if let end = timerEnd, end <= now {
            timerEnd = nil
            timerPaused = nil
            Self.chime()
            Notifier.post(title: "Timer done", body: "\(Fmt.duration(timerTotal)) timer finished.")
            LiveActivityCenter.shared.show(flash: .init(symbol: "timer", tint: Palette.orange, text: "Done"))
            stateChanged()
        }
        if let end = pomoEnd, end <= now {
            let finished = phase
            Self.chime()
            switch finished {
            case .focus:
                // Credits the linked to-do and shows the "Focus done · <task>" banner.
                if let task = PomodoroTaskLink.shared.focusCompleted() {
                    let done = PomodoroTaskLink.shared.autoComplete ? " Marked as done." : ""
                    Notifier.post(title: "Focus done · \(task)", body: "Nice work.\(done) Time for a break.")
                } else {
                    Notifier.post(title: "Focus session complete", body: "Nice work. Time for a break.")
                }
            case .shortBreak, .longBreak:
                Notifier.post(title: "Break is over", body: "Ready for the next focus session?")
            }
            advancePhase(completed: true)
        }
    }

    static func chime() {
        (NSSound(named: "Glass") ?? NSSound(named: "Ping"))?.play()
    }

    private func syncFocusSound() {
        guard config.soundDuringFocus else { return }
        let player = FocusSoundPlayer.shared
        if pomoRunning && phase == .focus {
            if !player.isPlaying { player.play(byPomodoro: true) }
        } else if player.isPlaying && player.startedByPomodoro {
            player.stop()
        }
    }

    // MARK: Live activity

    func publishLive() {
        // A screen recording owns the closed notch while it runs.
        if ScreenRecorder.shared.isRecording { return }
        var order: [Kind] = [lastStarted]
        for k in [Kind.pomodoro, .timer, .stopwatch] where !order.contains(k) { order.append(k) }
        // Prefer anything running over anything paused.
        let running = order.filter(isRunning)
        let paused = order.filter { !isRunning($0) && !isIdle($0) }
        let pick = running.first ?? paused.first
        let new = pick.map(activity(for:))
        if LiveActivityCenter.shared.timer != new { LiveActivityCenter.shared.timer = new }
    }

    private func isRunning(_ k: Kind) -> Bool {
        switch k { case .timer: timerRunning; case .stopwatch: swRunning; case .pomodoro: pomoRunning }
    }

    private func isIdle(_ k: Kind) -> Bool {
        switch k { case .timer: timerIdle; case .stopwatch: swIdle; case .pomodoro: pomoIdle }
    }

    private func activity(for k: Kind) -> LiveActivityCenter.TimerActivity {
        switch k {
        case .timer:
            return .init(symbol: "timer", tint: Palette.orange, endDate: timerEnd, startDate: nil,
                         pausedText: timerRunning ? nil : Fmt.clock(timerRemaining()))
        case .stopwatch:
            return .init(symbol: "stopwatch", tint: Palette.yellow, endDate: nil, startDate: swStart,
                         pausedText: swRunning ? nil : Fmt.clock(swElapsed()))
        case .pomodoro:
            return .init(symbol: phase.symbol, tint: phase.tint, endDate: pomoEnd, startDate: nil,
                         pausedText: pomoRunning ? nil : Fmt.clock(pomoRemaining()))
        }
    }

    // MARK: Persistence

    private func persist() {
        Store.save(Snapshot(timerTotal: timerTotal, timerEnd: timerEnd, timerPaused: timerPaused,
                            swStart: swStart, swPaused: swPaused, laps: laps, config: config,
                            phase: phase, pomoEnd: pomoEnd, pomoPaused: pomoPaused,
                            focusInCycle: focusInCycle, sessionsToday: sessionsToday,
                            sessionsDay: sessionsDay, lastStarted: lastStarted), to: "timers")
    }
}

// MARK: - Water reminder

final class WaterReminder: ObservableObject {
    static let shared = WaterReminder()

    struct State: Codable {
        var glasses = 0
        var day = ""
        var goal = 8
        var nudge = false
        var interval = 30
        var lastNudge: Date?
    }

    @Published private(set) var state: State
    private var timer: Timer?

    static let intervals = [15, 30, 45, 60, 90, 120]

    private init() {
        state = Store.load(State.self, from: "water") ?? State()
        rollDay()
    }

    var glasses: Int { state.glasses }

    func start() {
        timer?.invalidate()
        let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in self?.check() }
        t.tolerance = 10
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func add(_ delta: Int) {
        rollDay()
        state.glasses = max(0, min(40, state.glasses + delta))
        if delta > 0 { state.lastNudge = Date() } // drinking resets the nudge clock
        save()
        if delta > 0 && state.glasses == state.goal {
            LiveActivityCenter.shared.show(flash: .init(symbol: "drop.fill", tint: Palette.teal, text: "Goal!"))
        }
    }

    func setNudge(_ on: Bool) {
        state.nudge = on
        if on { state.lastNudge = Date(); Notifier.requestAuthorization() }
        save()
    }

    func setInterval(_ minutes: Int) { state.interval = minutes; save() }
    func setGoal(_ g: Int) { state.goal = max(1, min(20, g)); save() }

    private func rollDay() {
        let today = TimerService.dayKey()
        if state.day != today { state.day = today; state.glasses = 0 }
    }

    private func check() {
        let before = state.day
        rollDay()
        if before != state.day { save() }
        guard state.nudge else { return }
        let hour = Calendar.current.component(.hour, from: Date())
        guard (8..<22).contains(hour) else { return } // no nudges at night
        let last = state.lastNudge ?? .distantPast
        guard Date().timeIntervalSince(last) >= TimeInterval(state.interval * 60) else { return }
        state.lastNudge = Date()
        save()
        Notifier.post(title: "Time for some water", body: "\(state.glasses) of \(state.goal) glasses so far today.")
    }

    private func save() {
        objectWillChange.send()
        Store.save(state, to: "water")
    }
}
